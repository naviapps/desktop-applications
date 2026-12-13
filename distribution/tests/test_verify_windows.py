"""Check the Desktop Applications-specific Windows acceptance policy."""

import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, call, patch

from distribution import verify_windows as driver


class WindowsAcceptanceTests(unittest.TestCase):
    def test_checks_both_owned_x64_executables_before_running_lifecycle_fixture(self):
        with tempfile.TemporaryDirectory() as temporary:
            candidate = Path(temporary)
            output = candidate / "fixture-build"
            release = output / driver.TARGET / "release"
            target = release / "desktop-applications-test-target.exe"
            controller = release / "desktop-applications-windows-acceptance.exe"
            events = Mock()
            with patch.object(driver.windows, "require_pe_machine", events.verify_pe):
                evidence = driver.run_desktop_fixture(candidate, events.run)

        self.assertEqual(
            events.mock_calls,
            [
                call.run(
                    "cargo",
                    "build",
                    "--manifest-path",
                    driver.ROOT / "fixtures/acceptance/windows/Cargo.toml",
                    "--target",
                    driver.TARGET,
                    "--target-dir",
                    output,
                    "--release",
                    "--locked",
                    "--offline",
                ),
                call.verify_pe(target, "x64"),
                call.verify_pe(controller, "x64"),
                call.run(controller, target),
            ],
        )
        self.assertEqual(
            evidence["acceptance"],
            [
                "Rust identity/lifecycle",
                "C ownership",
                "owned separate-process application lifecycle",
            ],
        )

    def test_distribution_command_selects_c_consumer_and_owned_lifecycle_fixture(self):
        with (
            patch.object(driver.sys, "platform", "win32"),
            patch.object(driver, "accept_x64", return_value="arm64") as accept,
        ):
            driver.main([])

        accept.assert_called_once_with(
            driver.ROOT,
            c_fixture="fixtures/consumers/c/main.c",
            receipt_name="desktop-applications-windows.json",
            sdk_fixture=driver.run_desktop_fixture,
            require_fingerprint=False,
        )
