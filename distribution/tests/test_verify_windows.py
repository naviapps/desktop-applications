"""SDK acceptance consumes the shared builder's output, including redirected Cargo builds."""

import hashlib
import json
import os
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import Mock, call, patch

from sdk_tooling import artifacts as artifact_operations
from sdk_tooling import windows_delivery
from sdk_tooling.distribution import NUGET_PROJECT_FILES, load_plan
from sdk_tooling.manifest import MANIFEST, read_section

from distribution import nuget
from distribution import verify_windows as driver


class WindowsOutputTests(unittest.TestCase):
    @staticmethod
    def prepare_project(root, package_id="NaviApps.Fixture", project="product/Bridge.csproj"):
        if not read_section(root, "distribution", required=False):
            with (root / MANIFEST).open("a", encoding="utf-8") as manifest:
                manifest.write(
                    f'\n[distribution.nuget]\npackage_id = "{package_id}"\n'
                    f'project = "{project}"\nnuget_config = "bindings/dotnet/NuGet.Config"\n'
                    'readme = "bindings/dotnet/README.md"\nlicense = "LICENSE"\n'
                )
        packaging = load_plan(root.resolve())["nuget"]
        for key in NUGET_PROJECT_FILES:
            path = root / packaging[key]
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()

    def consume_fixture(self, root, work, verified_hashes, **options):
        manifest = root / MANIFEST
        if not manifest.exists():
            manifest.write_text(
                '[checks.nuget]\npackage_id = "NaviApps.DesktopApplications"\n'
                'fixtures = ["fixtures/consumers/dotnet/Program.cs"]\n',
                encoding="utf-8",
            )
        checks = read_section(root, "checks")
        self.prepare_project(root, checks["nuget"]["package_id"])
        nuget.pack_and_consume(
            root,
            checks,
            dotnet="dotnet",
            env={},
            version="0.1.0",
            work=work,
            verified_hashes=verified_hashes,
            **({"reviewed_support": {}} | options),
        )

    def test_source_only_uses_declared_binding_and_framework_paths(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            (root / MANIFEST).write_text(
                '[checks.windows_bindings]\nprojects = ["fixtures/Bindings.csproj"]\n'
                '[checks.rust_c.c]\nframework = "artifacts/CFixture.framework"\n'
                '[checks.nuget]\npackage_id = "NaviApps.Fixture"\n',
                encoding="utf-8",
            )
            self.prepare_project(root)
            environment = {"DOTNET_BIN": "pinned-dotnet"}
            with (
                patch.object(nuget, "ROOT", root),
                patch.object(nuget.managed, "subprocess_environment", return_value=environment),
                patch.object(nuget.managed, "run_managed") as run,
                patch.object(nuget, "prepare_generated") as prepare,
                patch.object(nuget, "pack_and_consume") as pack,
            ):
                nuget.main(["--source-only"])
            run.assert_called_once_with(
                "pinned-dotnet",
                root / "fixtures/Bindings.csproj",
                cwd=root,
                env=environment,
                properties={
                    "DesktopApplicationsNativeLibrary": str(
                        Path("../artifacts/CFixture.framework/CFixture")
                    ),
                    "UseSharedCompilation": "false",
                },
                nuget_config=None,
                verify_style=False,
            )
            prepare.assert_not_called()
            pack.assert_not_called()

    def test_nuget_rejects_a_different_windows_library_before_consumer_execution(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            work = root / "pack"
            member = "runtimes/win-x64/native/desktop_applications.dll"
            library = work / member
            library.parent.mkdir(parents=True)
            library.write_bytes(b"accepted DLL")
            digest = hashlib.sha256(b"accepted DLL").hexdigest()

            def pack(dotnet, project, *, output, **options):
                with zipfile.ZipFile(
                    output / "NaviApps.DesktopApplications.0.1.0.nupkg", "w"
                ) as archive:
                    archive.writestr(member, b"different package DLL")
                    archive.write(root / "bindings/dotnet/README.md", "README.md")
                    archive.write(root / "LICENSE", "LICENSE")

            with (
                patch.object(nuget.managed, "pack_project", side_effect=pack) as pack_project,
                patch.object(nuget.packages, "run_isolated_consumer") as consumer,
                self.assertRaisesRegex(ValueError, "Packaged bytes differ from the accepted input"),
            ):
                self.consume_fixture(root, work, {member: digest}, runtime="win-x64")
            pack_project.assert_called_once()
            consumer.assert_not_called()

    def test_nuget_stages_a_universal_library_once_and_rejects_mutation(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            library = root / "libdesktop_applications.dylib"
            library.write_bytes(b"verified framework")
            members = [f"runtimes/{rid}/native/{library.name}" for rid in nuget.MACOS_RUNTIMES]
            digest = hashlib.sha256(library.read_bytes()).hexdigest()

            work = root / "pack"

            def pack(dotnet, project, *, output, **options):
                (output / members[0]).write_bytes(b"changed after staging")
                self.assertEqual((output / members[1]).read_bytes(), b"verified framework")
                with zipfile.ZipFile(
                    output / "NaviApps.DesktopApplications.0.1.0.nupkg", "w"
                ) as archive:
                    for member in members:
                        archive.write(output / member, member)
                    archive.write(root / "bindings/dotnet/README.md", "README.md")
                    archive.write(root / "LICENSE", "LICENSE")

            with (
                patch.object(nuget.managed, "pack_project", side_effect=pack),
                patch.object(
                    artifact_operations, "stage_file", wraps=artifact_operations.stage_file
                ) as stage,
                self.assertRaisesRegex(ValueError, "Packaged bytes differ from the accepted input"),
            ):
                hashes = nuget.stage_macos_runtime(library, work, digest, "desktop_applications")
                self.consume_fixture(root, work, hashes)
            stage.assert_called_once()
            self.assertEqual(library.read_bytes(), b"verified framework")

    def test_macos_nuget_retains_the_verified_receipt_and_binary_digest(self):
        for change in ("receipt", "library"):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                artifact = root / "Artifacts/CExample.xcframework"
                library = artifact / "macos-arm64_x86_64/CExample.framework/CExample"
                library.parent.mkdir(parents=True)
                library.write_bytes(b"verified native library")
                receipt = artifact.parent / "native-build.json"
                digest = hashlib.sha256(library.read_bytes()).hexdigest()
                receipt.write_text(
                    json.dumps({"outputs": {library.relative_to(root).as_posix(): digest}}),
                    encoding="utf-8",
                )
                (root / MANIFEST).write_text(
                    '[checks.nuget]\npackage_id = "NaviApps.Fixture"\n'
                    'fixtures = ["fixtures/consumers/dotnet/Program.cs"]\n',
                    encoding="utf-8",
                )
                native = Mock(
                    version="0.1.0",
                    artifact=artifact,
                    module="CExample",
                    library="example",
                    receipt=receipt,
                )
                managed = Mock()
                if change == "receipt":
                    native.verify.side_effect = lambda *_: receipt.write_bytes(b"{}")
                    expected = "receipt or framework path changed"
                else:
                    managed.side_effect = lambda *_, **__: library.write_bytes(b"unaccepted bytes")
                    expected = "Native staging changed the accepted artifact bytes"
                with (
                    patch.object(sys, "platform", "darwin"),
                    patch.object(nuget, "ROOT", root),
                    patch.object(nuget, "prepare_generated"),
                    patch.object(nuget, "support_inputs", return_value={}),
                    patch.object(nuget, "xcframework", return_value=native),
                    patch.object(nuget, "run_source_managed", managed),
                    patch.object(
                        nuget.managed,
                        "subprocess_environment",
                        return_value={"DOTNET_BIN": "dotnet"},
                    ),
                    patch.object(nuget.managed, "pack_project") as pack,
                    self.assertRaisesRegex(ValueError, expected),
                ):
                    nuget.main(["--retain-packages"])
                pack.assert_not_called()
                self.assertEqual(managed.call_count, int(change == "library"))
                self.assertFalse((root / ".native-build/macos-packages").exists())

    def test_retained_macos_feed_preserves_combined_package_and_refuses_replacement(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            package = root / "NaviApps.DesktopApplications.0.1.0.nupkg"
            package.write_bytes(b"accepted macOS package")
            digest = hashlib.sha256(package.read_bytes()).hexdigest()
            native_receipt = b"accepted native receipt"
            combined = root / ".native-build/packages" / package.name
            combined.parent.mkdir(parents=True)
            combined.write_bytes(b"combined package")
            feed = combined.parent.with_name("macos-packages")

            nuget.retain_macos_package(package, digest, feed, native_receipt)

            retained = feed / package.name
            self.assertEqual(retained.read_bytes(), package.read_bytes())
            self.assertEqual(
                json.loads(retained.with_suffix(".nupkg.json").read_bytes()),
                {
                    "package": package.name,
                    "sha256": digest,
                    "runtimes": ["osx-arm64", "osx-x64"],
                    "nativeBuildSha256": hashlib.sha256(native_receipt).hexdigest(),
                },
            )
            with self.assertRaisesRegex(FileExistsError, "existing macOS NuGet feed"):
                nuget.retain_macos_package(package, digest, feed, native_receipt)
            self.assertEqual(retained.read_bytes(), package.read_bytes())
            self.assertEqual(combined.read_bytes(), b"combined package")

    def test_nuget_fixture_does_not_replace_the_delivery_package(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            consumer = root / "fixtures/selected/Standalone.cs"
            consumer.parent.mkdir(parents=True)
            consumer.write_text("using NaviApps.DesktopApplications;", encoding="utf-8")
            (root / MANIFEST).write_text(
                '[checks.nuget]\npackage_id = "NaviApps.Fixture"\n'
                'fixtures = ["fixtures/selected/Standalone.cs"]\n',
                encoding="utf-8",
            )
            package = root / ".native-build/packages/NaviApps.Fixture.0.1.0.nupkg"
            package.parent.mkdir(parents=True)
            package.write_bytes(b"previous package")
            bindings = Mock()
            bindings.pack_project.side_effect = lambda dotnet, project, *, output, **options: (
                output / package.name
            ).write_bytes(b"new package")
            bindings.audit_package.return_value = hashlib.sha256(b"new package").hexdigest()
            support = {"@sdk-tooling/sdk_tooling/nuget.py": "a" * 64}
            reviewed_support = support.copy()

            def consume(*args, **kwargs):
                self.assertEqual(kwargs["source"], consumer.read_text(encoding="utf-8"))
                self.assertEqual(kwargs["references"], {"NaviApps.Fixture": "0.1.0"})
                support["@sdk-tooling/sdk_tooling/nuget.py"] = "b" * 64

            def read_support(checkout):
                self.assertEqual(checkout, root)
                return support.copy()

            bindings.run_isolated_consumer.side_effect = consume
            with (
                patch.multiple(nuget, managed=bindings, packages=bindings),
                patch.object(nuget, "support_inputs", side_effect=read_support),
                self.assertRaisesRegex(ValueError, "SDK support sources changed"),
            ):
                work = root / "pack"
                work.mkdir()
                self.consume_fixture(root, work, {}, reviewed_support=reviewed_support)
            self.assertEqual(package.read_bytes(), b"previous package")

    def test_dirty_checkout_stops_before_native_preparation(self):
        with (
            patch.dict(os.environ, {}, clear=True),
            patch.object(sys, "platform", "win32"),
            patch.object(windows_delivery, "checkout_status", return_value=("a" * 40, True)),
            patch.object(driver, "prepare_generated") as generate,
            self.assertRaisesRegex(ValueError, "requires a clean committed checkout"),
        ):
            driver.main([])
        generate.assert_not_called()

    def test_redirected_build_cannot_consume_missing_or_stale_legacy_output(self):
        for stale, snapshot, changed_source, changed_library in (
            (False, False, False, False),
            (True, False, False, False),
            (False, True, False, False),
            (True, True, False, False),
            (False, False, True, False),
            (False, False, False, True),
        ):
            with (
                self.subTest(
                    stale=stale,
                    snapshot=snapshot,
                    changed_source=changed_source,
                    changed_library=changed_library,
                ),
                tempfile.TemporaryDirectory() as temporary,
            ):
                root = Path(temporary).resolve()
                redirected = root / "redirected-cargo"
                published = root / ".native-build/accepted"
                published.mkdir(parents=True)
                library = published / "desktop_applications.dll"
                library.write_bytes(b"fresh SDK DLL")
                linker = published / "desktop_applications.dll.lib"
                linker.write_bytes(b"fresh import library")
                (root / "global.json").write_text(
                    '{"sdk":{"version":"10.0.403","rollForward":"disable"}}'
                )
                legacy = root / "target" / driver.TARGET / "release"
                if stale:
                    legacy.mkdir(parents=True)
                    (legacy / library.name).write_bytes(b"stale SDK DLL")
                consumer = root / "fixtures/consumers/dotnet/Program.cs"
                consumer.parent.mkdir(parents=True)
                consumer.write_bytes(
                    (driver.ROOT / "fixtures/consumers/dotnet/Program.cs").read_bytes()
                )
                managed_project = "bindings/dotnet/tests/selected/Bindings.csproj"
                manifest = (driver.ROOT / MANIFEST).read_text(encoding="utf-8")
                (root / MANIFEST).write_text(
                    manifest.replace(
                        "bindings/dotnet/tests/DesktopApplications.Tests/DesktopApplications.Tests.csproj",
                        managed_project,
                    ),
                    encoding="utf-8",
                )
                self.prepare_project(root, "NaviApps.DesktopApplications")
                unselected = root / "bindings/dotnet/runtimes/osx-arm64/native"
                unselected.mkdir(parents=True)
                (unselected / "libdesktop_applications.dylib").write_bytes(b"stale Mac library")
                env = {"CARGO_TARGET_DIR": str(redirected), "PATH": "owned-toolchain"}
                if snapshot:
                    env["VM_RUNNER_ARTIFACTS_DIR"] = str(root / "evidence")
                native = Mock(
                    version="0.1.0", library="desktop_applications", ffi=root / "crates/selected"
                )
                shared = Mock()
                shared.host_architecture.return_value = "arm64"
                shared.MSVC_TARGETS = {"arm64": "aarch64-pc-windows-msvc"}
                shared.native_environment.return_value = (env, root / "msvc", "dotnet")
                shared.build_library.return_value = published
                native_receipt = {
                    "toolchain": {
                        "backend": "msvc",
                        "host": "aarch64-pc-windows-msvc",
                        "target": driver.TARGET,
                    },
                    "outputs": {
                        path.name: hashlib.sha256(path.read_bytes()).hexdigest()
                        for path in (library, linker)
                    },
                    "exports": ["desktop_applications_abi_version"],
                }
                shared.verify_artifact.return_value = published, native_receipt
                (published / "native-build.json").write_text(json.dumps(native_receipt))

                bindings = Mock()

                def pack(dotnet, project, *, output, **options):
                    assets = options["properties"]["SdkNativeRuntimeAssets"]
                    self.assertEqual(assets, output / "runtimes")
                    asset = "win-x64/native/desktop_applications.dll"
                    self.assertEqual((assets / asset).read_bytes(), library.read_bytes())
                    self.assertEqual(
                        (assets / asset).with_suffix(".dll.lib").read_bytes(), linker.read_bytes()
                    )
                    with zipfile.ZipFile(
                        output / "NaviApps.DesktopApplications.0.1.0.nupkg", "w"
                    ) as archive:
                        archive.write(assets / asset, "runtimes/" + asset)

                bindings.pack_project.side_effect = pack
                bindings.audit_package.side_effect = lambda path, **_: hashlib.sha256(
                    path.read_bytes()
                ).hexdigest()

                def run(command, **_):
                    if command[:2] == ["cargo", "build"]:
                        output = Path(command[command.index("--target-dir") + 1])
                        target = output / driver.TARGET / "release"
                        target.mkdir(parents=True)
                        (target / "desktop-applications-test-target.exe").write_bytes(b"fixture")

                def run_managed(dotnet, project, *, arguments=(), **options):
                    if arguments:
                        (executable,) = arguments
                        source = (
                            executable.parents[1]
                            / "fixture-build"
                            / driver.TARGET
                            / "release/desktop-applications-test-target.exe"
                        )
                        self.assertEqual(executable.read_bytes(), b"fixture")
                        self.assertFalse(source.exists())
                        if changed_library:
                            accepted = Path(
                                options["properties"]["DesktopApplicationsNativeLibrary"]
                            )
                            accepted.write_bytes(b"changed DLL after managed acceptance")

                bindings.run_managed.side_effect = run_managed

                artifacts = Mock(wraps=artifact_operations)
                support = {"@sdk-tooling/sdk_tooling/nuget.py": "d" * 64}
                revisions = iter(("a" * 40, ("b" if changed_source else "a") * 40))

                def checkout_status(checkout, *, env):
                    if snapshot:
                        raise AssertionError("Captured workspaces have no Git metadata")
                    self.assertEqual(checkout, root)
                    return next(revisions), False

                with (
                    patch.dict(
                        os.environ,
                        {
                            "VM_RUNNER_SOURCE_COMMIT": "b" * 40,
                            "VM_RUNNER_SOURCE_FINGERPRINT": "c" * 64,
                        }
                        if snapshot
                        else {},
                        clear=True,
                    ),
                    patch.object(driver, "ROOT", root),
                    patch.object(sys, "platform", "win32"),
                    patch.object(driver, "read_section", wraps=read_section) as declaration,
                    patch.object(driver, "support_inputs", return_value=support) as capture_support,
                    patch.object(nuget, "support_inputs", return_value=support) as verify_support,
                    patch.object(driver, "prepare_generated") as generate,
                    patch.object(driver, "ffi_product", return_value=native),
                    patch.multiple(driver, artifacts=artifacts, managed=bindings, windows=shared),
                    patch.multiple(
                        windows_delivery, windows=shared, artifacts=artifacts, c_compiler=bindings
                    ),
                    patch.multiple(nuget, artifacts=artifacts, managed=bindings, packages=bindings),
                    patch.object(windows_delivery, "checkout_status", side_effect=checkout_status),
                    patch.object(windows_delivery.subprocess, "run", side_effect=run) as commands,
                    patch.object(
                        windows_delivery.subprocess, "check_output", return_value="10.0.403\n"
                    ),
                    patch.object(driver.platform, "platform", return_value="mock Windows ARM64"),
                    patch("builtins.print"),
                ):
                    if changed_source:
                        with self.assertRaisesRegex(
                            ValueError, "Source changed during Windows acceptance"
                        ):
                            driver.main([])
                        bindings.run_isolated_consumer.assert_called_once()
                        artifacts.write_json.assert_not_called()
                        continue
                    if changed_library:
                        with self.assertRaisesRegex(ValueError, "Staged DLL differs"):
                            driver.main([])
                        bindings.pack_project.assert_not_called()
                        artifacts.write_json.assert_not_called()
                        continue
                    driver.main(["--native-aot"] if snapshot else [])
                generate.assert_called_once_with(root)
                declaration.assert_called_once_with(root, "checks")
                capture_support.assert_called_once_with(root)
                verify_support.assert_called_once_with(root)
                shared.native_environment.assert_called_once_with(
                    "arm64",
                    {
                        "VM_RUNNER_SOURCE_COMMIT": "b" * 40,
                        "VM_RUNNER_SOURCE_FINGERPRINT": "c" * 64,
                    }
                    if snapshot
                    else {},
                    target_architecture="x64",
                )
                shared.build_library.assert_called_once_with(
                    native, env, root / "msvc", "x64", native_host="arm64"
                )
                self.assertEqual(env["CARGO_TARGET_DIR"], str(redirected))
                shared.verify_artifact.assert_called_once_with(native, "x64", environment=env)
                c = bindings.compile_c.call_args.kwargs
                native_directory = c["output"].parent
                candidate = native_directory.parents[2]
                builds = [
                    call.args[0]
                    for call in commands.call_args_list
                    if call.args[0][:2] == ["cargo", "build"]
                ]
                self.assertEqual(len(builds), 1)
                self.assertEqual(
                    builds[0][2:],
                    [
                        "--manifest-path",
                        str(root / "fixtures/acceptance/windows/Cargo.toml"),
                        "--target",
                        driver.TARGET,
                        "--target-dir",
                        str(candidate / "fixture-build"),
                        "--release",
                        "--locked",
                        "--offline",
                    ],
                )
                self.assertEqual(c["include_dirs"], [native.ffi / "include"])
                self.assertEqual(c["libraries"], [native_directory / linker.name])
                self.assertEqual(c["env"]["PATH"], "owned-toolchain")
                executable = candidate / "target-app/DesktopApplications.TestTarget.exe"
                shared_arguments = {
                    "cwd": root,
                    "env": env,
                    "properties": {
                        "RuntimeIdentifier": "win-x64",
                        "UseAppHost": "false",
                        "SelfContained": "false",
                        "DesktopApplicationsNativeLibrary": str(native_directory / library.name),
                    },
                    "verify_style": True,
                }
                self.assertEqual(
                    bindings.run_managed.call_args_list,
                    [
                        call(
                            "dotnet",
                            root / managed_project,
                            nuget_config=None,
                            **shared_arguments,
                        ),
                        call(
                            "dotnet",
                            root
                            / "fixtures/acceptance/windows/dotnet/DesktopApplications.WindowsAcceptance.csproj",
                            arguments=[executable],
                            nuget_config=root / "bindings/dotnet/NuGet.Config",
                            **shared_arguments,
                        ),
                    ],
                )
                self.assertEqual(
                    [item.args for item in shared.require_pe_machine.call_args_list],
                    [
                        (native_directory / library.name, "x64"),
                        (c["output"], "x64"),
                        (executable, "x64"),
                    ],
                )
                member = "runtimes/win-x64/native/desktop_applications.dll"
                runtime_files = bindings.audit_package.call_args.kwargs["runtime_files"]
                self.assertEqual(tuple(runtime_files), (member,))
                self.assertEqual(runtime_files[member], native_directory / library.name)
                artifacts.stage_file.assert_not_called()
                consumer = bindings.run_isolated_consumer.call_args.kwargs
                self.assertEqual(consumer["runtime"], "win-x64")
                self.assertEqual(consumer["native_aot"], snapshot)
                if snapshot:
                    self.assertEqual(
                        consumer["properties"]["DefineConstants"], "NATIVE_AOT_FIXTURE"
                    )
                    self.assertEqual(consumer["properties"]["ILLinkTreatWarningsAsErrors"], "true")
                self.assertIn(candidate, consumer["exclude_paths"])
                self.assertFalse(consumer.get("clear_environment"))
                destination = root / ("evidence" if snapshot else ".native-build")
                self.assertFalse(list(destination.rglob("*.nupkg")))
                if snapshot:
                    exported = destination / "sdk-windows/win-x64"
                    for name in (library.name, linker.name, "native-build.json"):
                        self.assertEqual(
                            (exported / name).read_bytes(), (published / name).read_bytes()
                        )
                receipt = json.loads(
                    (destination / "desktop-applications-windows.json").read_text()
                )
                self.assertEqual(receipt["source"], ("b" if snapshot else "a") * 40)
                self.assertEqual(receipt["hostArchitecture"], "arm64")
                self.assertEqual(receipt["runtime"], "win-x64")
                self.assertEqual(
                    receipt["acceptance"][-1],
                    "clean Native AOT NuGet consumer" if snapshot else "clean NuGet consumer",
                )
                self.assertEqual(receipt["supportInputs"], support)
                self.assertEqual(receipt["workspaceFingerprint"], "c" * 64 if snapshot else None)
                self.assertEqual(
                    receipt["dllSha256"], hashlib.sha256(library.read_bytes()).hexdigest()
                )
                self.assertEqual(receipt["exports"], ["desktop_applications_abi_version"])


if __name__ == "__main__":
    unittest.main()
