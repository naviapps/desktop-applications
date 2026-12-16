#!/usr/bin/env python3
"""Accept application effects in a unique owned app bundle, never an installed app."""

import argparse
import os
import plistlib
import shutil
import subprocess
import tempfile
import uuid
from pathlib import Path

FIXTURE = Path(__file__).resolve().parent
ROOT = FIXTURE.parents[2]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--build-only", action="store_true", help="Compile without launching apps")
    args = parser.parse_args(argv)
    env = os.environ.copy()
    build = [
        "swift",
        "build",
        "--package-path",
        str(FIXTURE),
        "-Xswiftc",
        "-warnings-as-errors",
    ]
    subprocess.run(build, check=True, env=env)
    if args.build_only:
        return
    binary = Path(subprocess.check_output([*build, "--show-bin-path"], text=True, env=env).strip())
    root = ROOT / ".native-build"
    root.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root, prefix="macos-") as temporary:
        work = Path(temporary)
        app = work / "DesktopApplications Target.app"
        executable = app / "Contents/MacOS"
        executable.mkdir(parents=True)
        shutil.copy2(binary / "Target", executable / "Target")
        (app / "Contents/Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleIdentifier": "com.naviapps.desktop-applications.acceptance."
                    + uuid.uuid4().hex,
                    "CFBundleExecutable": "Target",
                    "CFBundleName": "DesktopApplications Target",
                    "CFBundlePackageType": "APPL",
                    "CFBundleShortVersionString": "1.0",
                    "CFBundleVersion": "1",
                    "LSMinimumSystemVersion": "26.0",
                }
            )
        )
        subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True, env=env)
        subprocess.run([str(binary / "Host"), str(app), str(work)], check=True, env=env, timeout=90)


if __name__ == "__main__":
    main()
