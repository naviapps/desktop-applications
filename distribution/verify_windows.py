#!/usr/bin/env python3
"""Check the Windows x64 Rust SDK and exercise an owned application fixture."""

import argparse
import os
import sys
from pathlib import Path

from sdk_tooling import artifacts, windows
from sdk_tooling.distribution import ordinary_file
from sdk_tooling.windows_delivery import TARGET
from sdk_tooling.windows_rust_acceptance import RustAcceptance
from sdk_tooling.workspaces import temporary_workspace

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = Path("fixtures/acceptance/windows")


def rust_inputs(root):
    packages = (Path("crates/core"), Path("crates/windows"), FIXTURE)
    paths = [Path(name) for name in ("Cargo.toml", "Cargo.lock", "rust-toolchain.toml")]
    for package in packages:
        paths.append(package / "Cargo.toml")
        for directory in ("src", "tests"):
            paths.extend(
                path.relative_to(root) for path in (root / package / directory).rglob("*.rs")
            )
    return artifacts.hashes((ordinary_file(root, path) for path in paths), root)


def build_fixture(root, output, run):
    run(
        "cargo",
        "build",
        "--manifest-path",
        root / FIXTURE / "Cargo.toml",
        "--target",
        TARGET,
        "--target-dir",
        output,
        "--release",
        "--locked",
        "--offline",
    )
    release = output / TARGET / "release"
    target = ordinary_file(release, "desktop-applications-test-target.exe")
    controller = ordinary_file(release, "desktop-applications-windows-acceptance.exe")
    windows.require_pe_machine(target, "x64")
    windows.require_pe_machine(controller, "x64")
    return controller, target


def accept(root, environment):
    root = Path(root).resolve(strict=True)
    inputs = rust_inputs(root)
    acceptance = RustAcceptance(root, environment, disable_incremental=True)
    source_change_message = "Desktop Applications sources or tools changed during acceptance"

    def verify_sources():
        acceptance.verify_source(source_change_message)
        if rust_inputs(root) != inputs:
            raise ValueError(source_change_message)

    acceptance.fetch()
    acceptance.check("--workspace", "--exclude", "desktop-applications-ffi")
    with temporary_workspace(None, prefix="desktop-applications-x64-") as build:
        controller, target = build_fixture(root, build.resolve(), acceptance.run)
        binaries = (controller, target)
        inventory = artifacts.hashes(binaries, target.parent)
        verify_sources()
        acceptance.run(controller, target)
        if artifacts.hashes(binaries, target.parent) != inventory:
            raise ValueError("Rust application fixture executables changed during acceptance")
        verify_sources()

    output = acceptance.output("desktop-applications-windows-")
    receipt = output / "desktop-applications-windows.json"
    acceptance.write_receipt(
        receipt,
        {
            "rustInputs": inputs,
            "desktopExecutables": inventory,
            "acceptance": [
                "Rust identity/lifecycle",
                "owned separate-process application lifecycle",
            ],
        },
    )
    print(f"Windows x64 Desktop Applications Rust acceptance passed on {acceptance.host}.")
    print(f"Accepted Windows evidence: {receipt}")
    return receipt


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.parse_args(argv)
    if sys.platform != "win32":
        parser.error("Use an owned Windows worker for runtime acceptance")

    accept(ROOT, os.environ)


if __name__ == "__main__":
    main()
