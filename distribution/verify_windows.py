#!/usr/bin/env python3
"""Check the Windows x64 Rust SDK and exercise an owned application fixture."""

import argparse
import os
import platform
import subprocess
import sys
from pathlib import Path
from tempfile import mkdtemp

from sdk_tooling import artifacts, windows
from sdk_tooling import vm_environment as vm
from sdk_tooling.adapters import support_inputs
from sdk_tooling.distribution import ordinary_file
from sdk_tooling.windows_delivery import RID, TARGET, acceptance_source, locked_fetch_args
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


def acceptance_output(root, environment):
    if (runner_temp := environment.get("RUNNER_TEMP")) is not None:
        temporary = Path(runner_temp)
        if not temporary.is_absolute() or not temporary.is_dir():
            raise ValueError("Set RUNNER_TEMP to an absolute runner temporary directory")
        return temporary / "sdk-acceptance"
    return vm.artifacts_dir(environment) or root / ".native-build"


def accept(root, environment):
    root = Path(root).resolve(strict=True)

    def source_identity():
        return acceptance_source(
            root, match_actions=True, environment=environment, require_fingerprint=False
        )

    commit, fingerprint = source_identity()
    support = support_inputs(root)
    inputs = rust_inputs(root)

    def verify_sources():
        if (
            source_identity() != (commit, fingerprint)
            or support_inputs(root) != support
            or rust_inputs(root) != inputs
        ):
            raise ValueError("Desktop Applications sources or tools changed during acceptance")

    output_parent = acceptance_output(root, environment)
    if output_parent.is_symlink() or output_parent.is_junction():
        raise ValueError("Windows acceptance output requires its own directory")
    host = windows.host_architecture()
    env, _ = windows.native_msvc_environment(host, environment, target_architecture="x64")
    env.pop("CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUNNER", None)
    env.update(CARGO_INCREMENTAL="0", RUSTUP_AUTO_INSTALL="0")

    def run(*command):
        subprocess.run(command, cwd=root, env=env, check=True)

    workspace = (
        "--workspace",
        "--exclude",
        "desktop-applications-ffi",
        "--target",
        TARGET,
        "--locked",
        "--offline",
    )
    run(*locked_fetch_args(notice_targets=()))
    run("cargo", "clippy", *workspace, "--all-targets", "--", "-D", "warnings")
    run("cargo", "test", *workspace)
    with temporary_workspace(None, prefix="desktop-applications-x64-") as build:
        controller, target = build_fixture(root, build.resolve(), run)
        binaries = (controller, target)
        inventory = artifacts.hashes(binaries, target.parent)
        verify_sources()
        run(controller, target)
        if artifacts.hashes(binaries, target.parent) != inventory:
            raise ValueError("Rust application fixture executables changed during acceptance")
        verify_sources()

    output_parent.mkdir(parents=True, exist_ok=True)
    output = Path(mkdtemp(dir=output_parent, prefix="desktop-applications-windows-"))
    receipt = output / "desktop-applications-windows.json"
    artifacts.write_json(
        receipt,
        {
            "source": commit,
            "workspaceFingerprint": fingerprint,
            "target": TARGET,
            "runtime": RID,
            "hostArchitecture": host,
            "supportInputs": support,
            "rustInputs": inputs,
            "os": platform.platform(),
            "run": env.get("GITHUB_RUN_ID"),
            "attempt": env.get("GITHUB_RUN_ATTEMPT"),
            "desktopExecutables": inventory,
            "acceptance": [
                "Rust identity/lifecycle",
                "owned separate-process application lifecycle",
            ],
        },
    )
    print(f"Windows x64 Desktop Applications Rust acceptance passed on {host}.")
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
