#!/usr/bin/env python3
"""Build and validate the Windows x64 SDK on an owned Windows worker."""

import argparse
import platform
import subprocess
import sys
from pathlib import Path

from sdk_tooling import artifacts, c_compiler, windows
from sdk_tooling import vm_environment as vm
from sdk_tooling.adapters import support_inputs
from sdk_tooling.c_headers import prepare_generated
from sdk_tooling.native_plan import ffi_product
from sdk_tooling.windows_delivery import (
    RID,
    TARGET,
    acceptance_source,
    export_native,
    locked_fetch_args,
    stage_verified_library,
)
from sdk_tooling.workspaces import temporary_workspace

ROOT = Path(__file__).resolve().parents[1]


def source_identity(environment):
    return vm.source_identity(environment, require_fingerprint=False) or acceptance_source(
        ROOT, match_actions=True, environment=environment
    )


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


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.parse_args(argv)
    if sys.platform != "win32":
        parser.error("Use an owned Windows worker for runtime acceptance")

    host = windows.host_architecture()
    env, tools = windows.native_msvc_environment(host, target_architecture="x64")
    env["RUSTUP_AUTO_INSTALL"] = "0"

    def run(*command):
        subprocess.run(command, cwd=ROOT, env=env, check=True)

    source, fingerprint = source_identity(env)
    support = support_inputs(ROOT)
    run(*locked_fetch_args())
    prepare_generated(ROOT, env=env)
    native = ffi_product(ROOT)
    built = windows.build_library(native, env, tools, "x64", native_host=host)
    workspace = ("--workspace", "--target", TARGET, "--locked", "--offline")
    run("cargo", "clippy", *workspace, "--all-targets", "--", "-D", "warnings")
    run("cargo", "test", *workspace)

    output_dir = ROOT / ".native-build"
    evidence_dir = vm.artifacts_dir(env) or output_dir
    with (
        artifacts.build_lock(output_dir),
        temporary_workspace(output_dir, prefix="windows-x64-") as candidate,
    ):
        verified, native_receipt = windows.verify_artifact(native, "x64", environment=env)
        toolchain = {"backend": "msvc", "host": windows.MSVC_TARGETS[host], "target": TARGET}
        if verified != built or native_receipt.get("toolchain") != toolchain:
            raise ValueError("Windows x64 library differs from the selected host build")

        dll, import_library = stage_verified_library(native, built, candidate, native_receipt)
        outputs = native_receipt["outputs"]
        native_receipt_digest = artifacts.file_sha256(built / "native-build.json")
        windows.require_pe_machine(dll, "x64")
        executable = candidate / "abi.exe"
        c_compiler.compile_c(
            ROOT / "fixtures/consumers/c/main.c",
            output=executable,
            compiler=[tools / "cl.exe"],
            include_dirs=[native.ffi / "include"],
            libraries=[import_library],
            style="msvc",
            cwd=candidate,
            env=env,
        )
        windows.require_pe_machine(executable, "x64")
        run(executable)
        run_desktop_fixture(candidate, run)

        expected = {file.name: outputs[file.name] for file in (dll, import_library)}
        if artifacts.hashes((dll, import_library), candidate) != expected:
            raise ValueError("Staged Windows files changed during acceptance")
        if source_identity(env) != (source, fingerprint) or support_inputs(ROOT) != support:
            raise ValueError("SDK inputs changed during Windows acceptance")
        if windows.verify_artifact(native, "x64", environment=env) != (built, native_receipt):
            raise ValueError("The Windows native build changed during acceptance")
        evidence_dir.mkdir(parents=True, exist_ok=True)
        if evidence_dir.resolve() != output_dir.resolve():
            export_native(
                built, outputs | {"native-build.json": native_receipt_digest}, evidence_dir
            )
        receipt = {
            "source": source,
            "workspaceFingerprint": fingerprint,
            "target": TARGET,
            "runtime": RID,
            "hostArchitecture": host,
            "supportInputs": support,
            "os": platform.platform(),
            "exports": native_receipt["exports"],
            "run": env.get("GITHUB_RUN_ID"),
            "attempt": env.get("GITHUB_RUN_ATTEMPT"),
            "acceptance": [
                "Rust identity/lifecycle",
                "C ownership",
                "owned separate-process application lifecycle",
            ],
            "nativeBuildSha256": native_receipt_digest,
            "dllSha256": expected[dll.name],
        }
        artifacts.write_json(evidence_dir / "desktop-applications-windows.json", receipt)
    print(f"Windows x64 desktop-applications acceptance passed on {host}.")


if __name__ == "__main__":
    main()
