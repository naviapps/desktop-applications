#!/usr/bin/env python3
"""Pack selected verified native assets and test a fresh local NuGet consumer."""

import argparse
import hashlib
import json
import os
import shutil
import sys
from pathlib import Path

from sdk_tooling import artifacts
from sdk_tooling import dotnet as managed
from sdk_tooling import nuget as packages
from sdk_tooling.adapters import support_inputs
from sdk_tooling.artifacts import file_sha256
from sdk_tooling.c_headers import prepare_generated
from sdk_tooling.distribution import load_plan, ordinary_file
from sdk_tooling.manifest import read_section
from sdk_tooling.native_plan import sdk_relative_path
from sdk_tooling.nuget import retained_notice_files
from sdk_tooling.workspaces import temporary_workspace
from sdk_tooling.xcframework import xcframework

ROOT = Path(__file__).resolve().parents[1]
MACOS_RUNTIMES = ("osx-arm64", "osx-x64")
MACOS_FEED = ".native-build/macos-packages"


def run_source_managed(root, checks, dotnet, env, properties=None, *, explicit_feed=False):
    projects = checks["windows_bindings"]["projects"]
    if not isinstance(projects, list) or not projects:
        raise ValueError("Select at least one managed binding test project")
    resolved = root.resolve()
    verify_style = properties is not None
    if properties is None:
        packaging = load_plan(resolved)["nuget"]
        project = ordinary_file(resolved, packaging["project"])
        framework = root / sdk_relative_path(
            resolved, checks["rust_c"]["c"]["framework"], "C framework"
        )
        properties = {
            "DesktopApplicationsNativeLibrary": os.path.relpath(
                framework / framework.stem, project.parent
            ),
            # The shared environment disables MSBuild's servers. Keep the compiler local too.
            "UseSharedCompilation": "false",
        }
    for value in projects:
        project = root / sdk_relative_path(resolved, value, "managed binding project")
        managed.run_managed(
            dotnet,
            project,
            cwd=root,
            env=env,
            properties=properties,
            nuget_config=project.parent / "NuGet.Config" if explicit_feed else None,
            verify_style=verify_style,
        )


def pack_and_consume(
    root,
    checks,
    *,
    dotnet,
    env,
    version,
    work,
    verified_hashes,
    reviewed_support,
    runtime=None,
    native_aot=False,
    exclude_paths=(),
):
    resolved = root.resolve(strict=True)
    packaging = load_plan(resolved)["nuget"]
    package_id = packaging["package_id"]
    project = ordinary_file(resolved, packaging["project"])
    fixtures = checks["nuget"]["fixtures"]
    if not isinstance(fixtures, list) or not fixtures:
        raise ValueError("Select at least one NuGet consumer fixture")
    name = f"{package_id}.{version}.nupkg"
    managed.pack_project(
        dotnet,
        project,
        output=work,
        env=env,
        cwd=root,
        nuget_config=ordinary_file(resolved, packaging["nuget_config"]),
        properties={
            "Version": version,
            "SdkNativeRuntimeAssets": work / "runtimes",
        },
    )
    package = work / name
    digest = packages.audit_package(
        package,
        expected_files={
            "README.md": ordinary_file(resolved, packaging["readme"]),
            "LICENSE": ordinary_file(resolved, packaging["license"]),
            **retained_notice_files(
                resolved / "ThirdParty", packaging.get("notice_prefix", "licenses")
            ),
        },
        expected_sha256=verified_hashes,
        runtime_files={member: work / member for member in verified_hashes},
    )
    properties = {"Nullable": "enable", "TreatWarningsAsErrors": "true"}
    if native_aot:
        properties.update(
            DefineConstants="NATIVE_AOT_FIXTURE",
            ILLinkTreatWarningsAsErrors="true",
            JsonSerializerIsReflectionEnabledByDefault="false",
        )
    for fixture in fixtures:
        source = root / sdk_relative_path(resolved, fixture, "NuGet fixture")
        packages.run_isolated_consumer(
            dotnet,
            packages=[package],
            references={package_id: version},
            source=source.read_text(encoding="utf-8"),
            work_parent=work,
            env=env,
            runtime=runtime,
            exclude_paths=(root / "target", work, *exclude_paths),
            properties=properties,
            native_aot=native_aot,
        )
    if file_sha256(package) != digest:
        raise ValueError("NuGet package changed during isolated acceptance")
    if support_inputs(root) != reviewed_support:
        raise ValueError("SDK support sources changed during NuGet acceptance")
    return package, digest


def stage_macos_runtime(framework, work, digest, library):
    members = [f"runtimes/{rid}/native/lib{library}.dylib" for rid in MACOS_RUNTIMES]
    first, second = (work / member for member in members)
    artifacts.stage_file(framework, first, expected_sha256=digest)
    second.parent.mkdir(parents=True)
    shutil.copyfile(first, second)
    return dict.fromkeys(members, digest)


def retain_macos_package(package, digest, destination, native_receipt):
    with artifacts.build_lock(destination.parent):
        if os.path.lexists(destination):
            raise FileExistsError(f"Move the existing macOS NuGet feed first: {destination}")
        with temporary_workspace(destination.parent, prefix="macos-nuget-") as candidate:
            stage = candidate / "feed"
            artifacts.stage_file(package, stage / package.name, expected_sha256=digest)
            artifacts.write_json(
                stage / (package.name + ".json"),
                {
                    "package": package.name,
                    "sha256": digest,
                    "runtimes": MACOS_RUNTIMES,
                    "nativeBuildSha256": hashlib.sha256(native_receipt).hexdigest(),
                },
            )
            stage.rename(destination)
    print(f"Accepted macOS NuGet feed: {destination}")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--source-only", action="store_true", help="Run the managed source tests")
    mode.add_argument(
        "--retain-packages", action="store_true", help=f"Keep a verified local feed at {MACOS_FEED}"
    )
    args = parser.parse_args(argv)
    if sys.platform != "darwin" and not args.source_only:
        raise SystemExit("Run the Windows distribution fixture on an owned Windows worker.")
    destination = ROOT / MACOS_FEED
    if args.retain_packages and os.path.lexists(destination):
        parser.error(f"Move the existing macOS NuGet feed first: {destination}")

    env = managed.subprocess_environment()
    dotnet = env.get("DOTNET_BIN") or shutil.which("dotnet", path=env.get("PATH"))
    if not dotnet:
        raise SystemExit("Install .NET 10 or set DOTNET_BIN.")
    if args.source_only:
        run_source_managed(ROOT, read_section(ROOT, "checks"), dotnet, env)
        return
    support = support_inputs(ROOT)
    checks = read_section(ROOT, "checks")
    prepare_generated(ROOT, env=env, verify=True)
    native = xcframework(ROOT)
    framework = (
        native.artifact / "macos-arm64_x86_64" / (native.module + ".framework") / native.module
    )
    binary = framework.resolve(strict=True)
    receipt = native.receipt.read_bytes()

    def require_same_native_input(phase):
        if native.receipt.read_bytes() != receipt or framework.resolve(strict=True) != binary:
            raise ValueError(f"macOS native receipt or framework path changed during {phase}")

    native.verify(env)
    require_same_native_input("verification")
    digest = json.loads(receipt)["outputs"][binary.relative_to(ROOT.resolve()).as_posix()]
    run_source_managed(
        ROOT,
        checks,
        dotnet,
        env,
        {"DesktopApplicationsNativeLibrary": str(framework)},
        explicit_feed=True,
    )

    with temporary_workspace(None, prefix="desktop-applications-nuget-") as work:
        hashes = stage_macos_runtime(framework, work, digest, native.library)
        package, package_digest = pack_and_consume(
            ROOT,
            checks,
            dotnet=dotnet,
            env=env,
            version=native.version,
            work=work,
            verified_hashes=hashes,
            reviewed_support=support,
            exclude_paths=(framework.parent,),
        )
        require_same_native_input("NuGet acceptance")
        if args.retain_packages:
            retain_macos_package(package, package_digest, destination, receipt)
    print("Clean macOS NuGet fixture passed.")


if __name__ == "__main__":
    main()
