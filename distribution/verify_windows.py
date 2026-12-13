#!/usr/bin/env python3
"""Build and validate the Windows x64 SDK on an owned Windows worker."""

import argparse
import sys
from pathlib import Path

from sdk_tooling import windows
from sdk_tooling.windows_delivery import TARGET, accept_x64

ROOT = Path(__file__).resolve().parents[1]


def run_desktop_fixture(candidate, run):
    output = candidate / "fixture-build"
    run(
        "cargo",
        "build",
        "--manifest-path",
        ROOT / "fixtures/acceptance/windows/Cargo.toml",
        "--target",
        TARGET,
        "--target-dir",
        output,
        "--release",
        "--locked",
        "--offline",
    )
    release = output / TARGET / "release"
    target = release / "desktop-applications-test-target.exe"
    controller = release / "desktop-applications-windows-acceptance.exe"
    windows.require_pe_machine(target, "x64")
    windows.require_pe_machine(controller, "x64")
    run(controller, target)
    return {
        "acceptance": [
            "Rust identity/lifecycle",
            "C ownership",
            "owned separate-process application lifecycle",
        ]
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.parse_args(argv)
    if sys.platform != "win32":
        parser.error("Use an owned Windows worker for runtime acceptance")

    host = accept_x64(
        ROOT,
        c_fixture="fixtures/consumers/c/main.c",
        receipt_name="desktop-applications-windows.json",
        sdk_fixture=run_desktop_fixture,
        require_fingerprint=False,
    )
    print(f"Windows x64 desktop-applications acceptance passed on {host}.")


if __name__ == "__main__":
    main()
