"""Check the SDK's Windows acceptance driver with a redirected native build."""

import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import call, patch

from sdk_tooling import artifacts

from distribution import verify_windows as driver


class WindowsAcceptanceTests(unittest.TestCase):
    def run_acceptance(self, *, corrupt_stage=False, changed_source=False):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            built = root / "redirected/win-x64"
            built.mkdir(parents=True)
            library = built / "desktop_applications.dll"
            linker = built / "desktop_applications.dll.lib"
            library.write_bytes(b"accepted DLL")
            linker.write_bytes(b"accepted import library")
            outputs = artifacts.hashes((library, linker), built)
            native_receipt = {
                "toolchain": {
                    "backend": "msvc",
                    "host": "aarch64-pc-windows-msvc",
                    "target": driver.TARGET,
                },
                "exports": ["desktop_applications_abi_version"],
                "outputs": outputs,
            }
            receipt = built / "native-build.json"
            artifacts.write_json(receipt, native_receipt)
            env = {"CARGO_TARGET_DIR": str(built.parent), "VM_RUNNER_ARTIFACTS_DIR": root / "run"}
            tools = root / "msvc"
            native = SimpleNamespace(library=library.stem, ffi=root / "crates/ffi")
            executed = []

            def run(arguments, *, cwd, env: dict, check):
                self.assertEqual(cwd, root)
                self.assertTrue(check)
                self.assertEqual(env["CARGO_TARGET_DIR"], str(built.parent))
                if arguments[:2] == ("cargo", "build"):
                    output = (
                        arguments[arguments.index("--target-dir") + 1] / driver.TARGET / "release"
                    )
                    output.mkdir(parents=True)
                    for name in (
                        "desktop-applications-test-target.exe",
                        "desktop-applications-windows-acceptance.exe",
                    ):
                        (output / name).touch()
                elif isinstance(arguments[0], Path):
                    for executable in arguments:
                        self.assertTrue(executable.is_file())
                    executed.append(arguments)
                    if corrupt_stage and len(arguments) == 2:
                        staged = arguments[0].parents[3] / library.name
                        staged.write_bytes(b"unaccepted DLL")

            with (
                patch.object(driver, "ROOT", root),
                patch.object(driver.sys, "platform", "win32"),
                patch.object(driver.platform, "platform", return_value="mock Windows ARM64"),
                patch.object(driver, "ffi_product", return_value=native),
                patch.object(driver, "prepare_generated") as generate,
                patch.object(driver, "support_inputs", return_value={"sdk-tooling.toml": "digest"}),
                patch.object(
                    driver,
                    "source_identity",
                    side_effect=[
                        ("a" * 40, "b" * 64),
                        ("c" * 40 if changed_source else "a" * 40, "b" * 64),
                    ],
                ),
                patch.object(driver, "windows") as windows,
                patch.object(driver.subprocess, "run", side_effect=run) as commands,
                patch.object(
                    driver.c_compiler,
                    "compile_c",
                    side_effect=lambda *_, output, **__: output.touch(),
                ) as compile_c,
            ):
                windows.host_architecture.return_value = "arm64"
                windows.MSVC_TARGETS = {"arm64": "aarch64-pc-windows-msvc"}
                windows.native_msvc_environment.return_value = (env, tools)
                windows.build_library.return_value = built
                windows.verify_artifact.return_value = (built, native_receipt)
                if corrupt_stage or changed_source:
                    failure = (
                        "Staged Windows files changed" if corrupt_stage else "SDK inputs changed"
                    )
                    with self.assertRaisesRegex(ValueError, failure):
                        driver.main([])
                    self.assertFalse((root / "run").exists())
                    return
                driver.main([])

            windows.native_msvc_environment.assert_called_once_with(
                "arm64", target_architecture="x64"
            )
            generate.assert_called_once_with(root, env=env)
            windows.build_library.assert_called_once_with(
                native, env, tools, "x64", native_host="arm64"
            )
            c_args = compile_c.call_args.kwargs
            candidate = c_args["output"].parent
            self.assertEqual(c_args["libraries"], [candidate / linker.name])
            self.assertEqual(c_args["compiler"], [tools / "cl.exe"])
            self.assertEqual(c_args["include_dirs"], [native.ffi / "include"])
            controller, target = executed[1]
            self.assertEqual(executed[0], (candidate / "abi.exe",))
            self.assertEqual(
                windows.require_pe_machine.call_args_list,
                [
                    call(candidate / library.name, "x64"),
                    call(candidate / "abi.exe", "x64"),
                    call(target, "x64"),
                    call(controller, "x64"),
                ],
            )
            self.assertEqual(
                [
                    item.args[0][:2]
                    for item in commands.call_args_list
                    if item.args[0][0] == "cargo"
                ],
                [("cargo", action) for action in ("fetch", "clippy", "test", "build")],
            )
            inventory = outputs | {receipt.name: artifacts.file_sha256(receipt)}
            exported = root / "run/sdk-windows/win-x64"
            self.assertEqual(artifacts.hashes(artifacts.files(exported), exported), inventory)
            accepted = json.loads((root / "run/desktop-applications-windows.json").read_text())
            self.assertEqual(accepted["source"], "a" * 40)
            self.assertEqual(accepted["workspaceFingerprint"], "b" * 64)
            self.assertEqual(accepted["dllSha256"], outputs[library.name])
            self.assertIn("owned separate-process application lifecycle", accepted["acceptance"])

    def test_exports_the_native_sdk_exercised_by_independent_c_and_desktop_fixtures(self):
        self.run_acceptance()

    def test_rejects_staged_library_mutation(self):
        self.run_acceptance(corrupt_stage=True)

    def test_rejects_source_mutation(self):
        self.run_acceptance(changed_source=True)
