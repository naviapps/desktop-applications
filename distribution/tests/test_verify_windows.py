"""Check the Rust-only Desktop Applications Windows acceptance policy."""

import hashlib
import json
import struct
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from sdk_tooling import windows_rust_acceptance as support

from distribution import verify_windows as driver

CONTROLLER = "desktop-applications-windows-acceptance.exe"
TARGET = "desktop-applications-test-target.exe"
COMMIT = "b" * 40
FINGERPRINT = "c" * 64


def pe_header(machine):
    dos = b"MZ" + bytes(58) + struct.pack("<I", 64)
    return dos + b"PE\0\0" + struct.pack("<H", machine)


class WindowsAcceptanceTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        for name in (
            "Cargo.toml",
            "Cargo.lock",
            "rust-toolchain.toml",
            "crates/core/Cargo.toml",
            "crates/windows/Cargo.toml",
            "fixtures/acceptance/windows/Cargo.toml",
        ):
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        self.rust_source = self.root / "crates/windows/src/lib.rs"
        self.rust_source.parent.mkdir()
        self.rust_source.write_text("// original", encoding="utf-8")
        self.runner_temp = self.root / "runner"
        self.runner_temp.mkdir()
        self.environment = {
            "RUNNER_TEMP": str(self.runner_temp),
            "GITHUB_RUN_ID": "123",
            "GITHUB_RUN_ATTEMPT": "2",
        }
        self.compiler_environment = self.environment | {
            "CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUNNER": "old-interpreter"
        }
        self.machine = 0x8664
        self.alter_executable = False
        self.alter_source = False
        self.alter_source_during_build = False
        self.ran_lifecycle = False
        self.commands = []
        self.enterContext(
            patch.object(support, "acceptance_source", return_value=(COMMIT, FINGERPRINT))
        )
        self.enterContext(patch.object(support, "support_inputs", return_value={"fixtures": "d"}))
        self.enterContext(patch.object(support.platform, "platform", return_value="Windows"))
        self.enterContext(patch.object(support.windows, "host_architecture", return_value="arm64"))
        self.msvc = self.enterContext(
            patch.object(
                support.windows,
                "native_msvc_environment",
                return_value=(self.compiler_environment, None),
            )
        )
        self.enterContext(patch("builtins.print"))
        self.enterContext(patch.object(support.subprocess, "run", side_effect=self.run_command))

    def run_command(self, command, *, cwd, env, check):
        self.assertEqual(cwd, self.root)
        self.assertTrue(check)
        self.assertNotIn("CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUNNER", env)
        self.assertEqual(env["CARGO_INCREMENTAL"], "0")
        self.assertEqual(env["RUSTUP_AUTO_INSTALL"], "0")
        if command[0] == "cargo":
            self.commands.append(command)
            if command[1] == "build":
                build = command[command.index("--target-dir") + 1]
                release = build / driver.TARGET / "release"
                release.mkdir(parents=True)
                (release / CONTROLLER).write_bytes(pe_header(self.machine))
                (release / TARGET).write_bytes(pe_header(0x8664))
                if self.alter_source_during_build:
                    self.rust_source.write_text("// changed", encoding="utf-8")
            return

        controller, target = command
        self.assertEqual(controller.name, CONTROLLER)
        self.assertEqual(target.name, TARGET)
        self.ran_lifecycle = True
        if self.alter_executable:
            target.write_bytes(b"replaced")
        if self.alter_source:
            self.rust_source.write_text("// changed", encoding="utf-8")

    def receipt_paths(self):
        return list(self.runner_temp.glob("sdk-acceptance/*/desktop-applications-windows.json"))

    def test_checks_rust_workspace_and_records_the_executed_fixture(self):
        receipt = driver.accept(self.root, self.environment)

        self.assertTrue(self.ran_lifecycle)
        self.msvc.assert_called_once_with("arm64", self.environment, target_architecture="x64")
        self.assertEqual(
            [command[1] for command in self.commands], ["fetch", "clippy", "test", "build"]
        )
        for command in self.commands:
            self.assertIn("--locked", command)
            self.assertIn(driver.TARGET, command)
            if command[1] != "fetch":
                self.assertIn("--offline", command)
            if command[1] in {"clippy", "test"}:
                self.assertEqual(
                    command[command.index("--exclude") + 1], "desktop-applications-ffi"
                )
        build = self.commands[-1]
        self.assertIn("--release", build)
        self.assertEqual(
            build[build.index("--manifest-path") + 1], self.root / driver.FIXTURE / "Cargo.toml"
        )
        self.assertEqual(self.receipt_paths(), [receipt])
        evidence = json.loads(receipt.read_text())
        checksum = hashlib.sha256(pe_header(0x8664)).hexdigest()
        self.assertEqual(evidence["source"], COMMIT)
        self.assertEqual(evidence["workspaceFingerprint"], FINGERPRINT)
        self.assertEqual(evidence["hostArchitecture"], "arm64")
        self.assertEqual(evidence["target"], driver.TARGET)
        self.assertEqual(evidence["runtime"], "win-x64")
        self.assertEqual(evidence["supportInputs"], {"fixtures": "d"})
        self.assertEqual(evidence["os"], "Windows")
        self.assertEqual(evidence["run"], "123")
        self.assertEqual(evidence["attempt"], "2")
        self.assertEqual(
            evidence["rustInputs"]["crates/windows/src/lib.rs"],
            hashlib.sha256(b"// original").hexdigest(),
        )
        self.assertEqual(evidence["desktopExecutables"], {CONTROLLER: checksum, TARGET: checksum})
        self.assertIn("owned separate-process application lifecycle", evidence["acceptance"])

    def test_wrong_machine_is_rejected_before_execution(self):
        self.machine = 0xAA64
        with self.assertRaisesRegex(ValueError, "Expected target-native x64"):
            driver.accept(self.root, self.environment)
        self.assertFalse(self.ran_lifecycle)
        self.assertEqual(self.receipt_paths(), [])

    def test_modified_executable_cannot_publish_a_receipt(self):
        self.alter_executable = True
        with self.assertRaisesRegex(ValueError, "fixture executables changed"):
            driver.accept(self.root, self.environment)
        self.assertTrue(self.ran_lifecycle)
        self.assertEqual(self.receipt_paths(), [])

    def test_modified_source_cannot_publish_a_receipt(self):
        self.alter_source = True
        with self.assertRaisesRegex(ValueError, "sources or tools changed"):
            driver.accept(self.root, self.environment)
        self.assertTrue(self.ran_lifecycle)
        self.assertEqual(self.receipt_paths(), [])

    def test_source_modified_during_build_blocks_lifecycle_execution(self):
        self.alter_source_during_build = True
        with self.assertRaisesRegex(ValueError, "sources or tools changed"):
            driver.accept(self.root, self.environment)
        self.assertFalse(self.ran_lifecycle)
        self.assertEqual(self.receipt_paths(), [])

    def test_source_modified_during_msvc_setup_blocks_lifecycle_execution(self):
        def alter_source(*_arguments, **_options):
            self.rust_source.write_text("// changed", encoding="utf-8")
            return self.compiler_environment, None

        self.msvc.side_effect = alter_source
        with self.assertRaisesRegex(ValueError, "sources or tools changed"):
            driver.accept(self.root, self.environment)
        self.assertFalse(self.ran_lifecycle)
        self.assertEqual(self.receipt_paths(), [])
