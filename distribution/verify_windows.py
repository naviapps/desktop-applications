#!/usr/bin/env python3
"""Build and validate Windows x64 packages on an owned Windows worker."""

import argparse
import platform
import sys

from sdk_tooling import artifacts, windows
from sdk_tooling import dotnet as managed
from sdk_tooling import vm_environment as vm
from sdk_tooling.adapters import support_inputs
from sdk_tooling.c_headers import prepare_generated
from sdk_tooling.distribution import load_plan, ordinary_file
from sdk_tooling.manifest import read_section
from sdk_tooling.native_plan import ffi_product
from sdk_tooling.windows_delivery import (
    RID,
    TARGET,
    X64Acceptance,
    acceptance_source,
    export_native,
)
from sdk_tooling.workspaces import temporary_workspace

from distribution.nuget import ROOT, pack_and_consume, run_source_managed


def source_identity():
    return vm.source_identity(require_fingerprint=False) or acceptance_source(
        ROOT, match_actions=True
    )


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument(
        "--native-aot", action="store_true", help="Publish and run the win-x64 Native AOT consumer"
    )
    args = parser.parse_args(argv)
    if sys.platform != "win32":
        parser.error("Use an owned Windows worker for runtime acceptance")
    source, fingerprint = source_identity()
    prepare_generated(ROOT)
    native = ffi_product(ROOT)

    support = support_inputs(ROOT)
    checks = read_section(ROOT, "checks")
    output_dir = ROOT / ".native-build"
    acceptance = X64Acceptance(ROOT)
    env, dotnet = acceptance.env, acceptance.dotnet
    evidence_dir = vm.artifacts_dir(env) or output_dir
    built = acceptance.build(native)
    with (
        artifacts.build_lock(output_dir),
        temporary_workspace(output_dir, prefix="windows-x64-") as candidate,
    ):
        runtime = candidate / "runtimes" / RID / "native"
        dll, import_library, native_receipt = acceptance.stage(native, built, runtime)
        native_receipt_digest = artifacts.file_sha256(built / "native-build.json")
        windows.require_pe_machine(dll, "x64")
        acceptance.run_c(
            ROOT / "fixtures/consumers/c/main.c",
            include_directory=native.ffi / "include",
            import_library=import_library,
        )
        run_managed_fixtures(acceptance, candidate, dll, checks)
        dll_hash = native_receipt["outputs"][dll.name]
        if artifacts.file_sha256(dll) != dll_hash:
            raise ValueError("Staged DLL differs from its verified native receipt")
        pack_and_consume(
            ROOT,
            checks,
            dotnet=dotnet,
            work=candidate,
            env=env,
            version=native.version,
            verified_hashes={dll.relative_to(candidate).as_posix(): dll_hash},
            runtime=RID,
            reviewed_support=support,
            native_aot=args.native_aot,
        )
        if source_identity() != (source, fingerprint):
            raise ValueError("Source changed during Windows acceptance")
        evidence_dir.mkdir(parents=True, exist_ok=True)
        if evidence_dir.resolve() != output_dir.resolve():
            export_native(
                built,
                native_receipt["outputs"] | {"native-build.json": native_receipt_digest},
                evidence_dir,
            )
        receipt = {
            "source": source,
            "workspaceFingerprint": fingerprint,
            "target": TARGET,
            "runtime": RID,
            "hostArchitecture": acceptance.host,
            "supportInputs": support,
            "os": platform.platform(),
            "exports": native_receipt["exports"],
            "run": env.get("GITHUB_RUN_ID"),
            "attempt": env.get("GITHUB_RUN_ATTEMPT"),
            "acceptance": [
                "Rust identity/lifecycle",
                "C ownership",
                ".NET common contracts",
                "owned separate-process application lifecycle",
                "clean Native AOT NuGet consumer" if args.native_aot else "clean NuGet consumer",
            ],
            "nativeBuildSha256": native_receipt_digest,
            "dllSha256": dll_hash,
        }
        artifacts.write_json(evidence_dir / "desktop-applications-windows.json", receipt)
    print(f"Windows x64 desktop-applications acceptance passed on {acceptance.host}.")


def run_managed_fixtures(acceptance, candidate, dll, checks):
    properties = {
        "RuntimeIdentifier": RID,
        "UseAppHost": "false",
        "SelfContained": "false",
        "DesktopApplicationsNativeLibrary": str(dll),
    }
    run_source_managed(ROOT, checks, acceptance.dotnet, acceptance.env, properties)

    output = candidate / "fixture-build"
    acceptance.run(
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
    executable = candidate / "target-app/DesktopApplications.TestTarget.exe"
    executable.parent.mkdir()
    (output / TARGET / "release/desktop-applications-test-target.exe").rename(executable)
    windows.require_pe_machine(executable, "x64")
    resolved = ROOT.resolve()
    packaging = load_plan(resolved)["nuget"]
    managed.run_managed(
        acceptance.dotnet,
        ROOT / "fixtures/acceptance/windows/dotnet/DesktopApplications.WindowsAcceptance.csproj",
        cwd=ROOT,
        env=acceptance.env,
        arguments=[executable],
        properties=properties,
        nuget_config=ordinary_file(resolved, packaging["nuget_config"]),
        verify_style=True,
    )


if __name__ == "__main__":
    main()
