#!/usr/bin/env python3
"""Accept application effects in a unique owned app bundle, never an installed app."""

import argparse
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

FIXTURE = Path(__file__).resolve().parent
ROOT = FIXTURE.parents[2]
PACKAGE = "desktop-applications-macos-acceptance"
HOST = "desktop-applications-macos-host"
TARGET = "desktop-applications-macos-target"


def build_fixture(env):
    command = [
        "cargo",
        "build",
        "--manifest-path",
        str(ROOT / "Cargo.toml"),
        "--package",
        PACKAGE,
        "--bins",
        "--locked",
        "--offline",
        "--message-format=json-render-diagnostics",
    ]
    executables = {}
    with subprocess.Popen(command, cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE) as process:
        for line in process.stdout:
            message = json.loads(line)
            if message["reason"] == "compiler-message":
                rendered = message["message"]["rendered"]
                if rendered:
                    sys.stderr.write(rendered)
            if message["reason"] == "compiler-artifact" and message["executable"]:
                name = message["target"]["name"]
                if name in (HOST, TARGET):
                    executables[name] = Path(message["executable"])
        result = process.wait()
    if result:
        raise subprocess.CalledProcessError(result, command)
    if executables.keys() != {HOST, TARGET}:
        raise RuntimeError("Cargo did not produce both owned fixture executables")
    return executables


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--build-only", action="store_true", help="Compile without launching apps")
    mode.add_argument("--binaries-dir", type=Path, help="Use verified host-built executables")
    args = parser.parse_args(argv)
    if sys.platform != "darwin":
        parser.error("The owned acceptance fixture requires macOS")
    env = os.environ.copy()
    env["MACOSX_DEPLOYMENT_TARGET"] = "26.0"
    if args.binaries_dir is None:
        executables = build_fixture(env)
    else:
        executables = {name: args.binaries_dir.resolve() / name for name in (HOST, TARGET)}
        for binary in executables.values():
            if not binary.is_file() or not os.access(binary, os.X_OK):
                parser.error(f"Missing executable: {binary}")
    if args.build_only:
        return
    root = ROOT / ".native-build"
    root.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root, prefix="macos-") as temporary:
        work = Path(temporary)
        app = work / "DesktopApplications Target.app"
        executable = app / "Contents/MacOS"
        executable.mkdir(parents=True)
        shutil.copy2(executables[TARGET], executable / "Target")
        (app / "Contents/Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleIdentifier": "com.naviapps.desktop-applications.acceptance."
                    + uuid.uuid4().hex,
                    "CFBundleExecutable": "Target",
                    "CFBundleDisplayName": "Desktop Applications Acceptance Display Name",
                    "CFBundleName": "DesktopApplications Target",
                    "CFBundlePackageType": "APPL",
                    "LSMinimumSystemVersion": "26.0",
                }
            )
        )
        subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True, env=env)
        subprocess.run(
            [str(executables[HOST]), str(app), str(work)], check=True, env=env, timeout=90
        )


if __name__ == "__main__":
    main()
