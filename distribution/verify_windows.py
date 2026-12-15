#!/usr/bin/env python3
"""Check the Windows x64 Rust SDK and exercise an owned application fixture."""

import argparse
import os
import sys
from pathlib import Path

from sdk_tooling import artifacts
from sdk_tooling.distribution import ordinary_file
from sdk_tooling.windows_delivery import TARGET
from sdk_tooling.windows_rust_acceptance import FixtureInventory, RustAcceptance, fixture_executable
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
        build = build.resolve()
        acceptance.build(
            "--manifest-path", root / FIXTURE / "Cargo.toml", "--release", target_dir=build
        )
        release = build / TARGET / "release"
        target = fixture_executable(release, "desktop-applications-test-target.exe")
        controller = fixture_executable(release, "desktop-applications-windows-acceptance.exe")
        inventory = FixtureInventory(target.parent, (controller, target))
        verify_sources()
        acceptance.run(controller, target)
        inventory.verify_unchanged("Rust application fixture executables changed during acceptance")
        verify_sources()

    output = acceptance.output("desktop-applications-windows-")
    receipt = output / "desktop-applications-windows.json"
    acceptance.write_receipt(
        receipt,
        {
            "rustInputs": inputs,
            "desktopExecutables": inventory.hashes,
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
