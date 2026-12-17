# Owned macOS application acceptance

Run OS acceptance only in an owned, isolated macOS GUI guest. Verify macOS 26
separately from newer runtimes. The [runner](acceptance.py) stages a windowed Target
app with a unique bundle identifier in a temporary work root and runs the Host.
Both executables use the workspace's locked Rust dependencies and the AppKit SDK.

Prepare the pinned toolchain and fetch the locked Cargo dependencies using
[development and validation](../../../README.md#development-and-validation).
Run these checks from the SDK root to test the opening request and compile the
fixture without launching apps.

```sh
mise exec -- cargo test -p desktop-applications-macos --locked --offline opening_request
mise exec -- python3 -B fixtures/acceptance/macos/acceptance.py --build-only
```

In the owned guest, use the following command if it has the pinned Rust toolchain
and locked Cargo cache. Omit the case variable to include lifecycle acceptance.

```sh
DESKTOP_APPLICATIONS_ACCEPTANCE_CASE=opening-cancellation \
  mise exec -- python3 -B fixtures/acceptance/macos/acceptance.py
```

## Opening cancellation

The Host installs the result callback and commits dispatch through the Rust
opening request. It then cancels at the dispatch boundary and hands the request
to live AppKit. Cancellation must win within two seconds, and the subsequent
AppKit callback must not produce a second result. The Host resolves the next
launch by name from the fixture directory. It must complete from its own AppKit
callback, and both receipts must identify distinct owned processes.

Success prints `Native macOS cancellation before a real late AppKit callback and
independent next launch passed.` Cleanup waits for dispatched callbacks, then
terminates only processes matching both the unique identifier and staged path.
Each Target exits if the Host dies or its bounded lifetime expires. The runner
removes the staged app and temporary work root.

## Lifecycle acceptance

The default run opens the Target by URL in accepting mode and by registered
identifier in refusing mode. The refusing case supplies the owned bundle through
a fixture workspace registration lookup. The Host dispatches both configurations
through live AppKit, observes launch and termination, and rejects a stale process
creation token. The termination-only observer is dropped before the next launch,
while the full observer continues to receive events. The Host checks an accepted
hide request against the resulting AppKit state, or compares rejection against a
direct AppKit request for the same owned process. It requests activation and
revalidates the process off the main thread before and after termination. It
verifies graceful termination, refusal and forced termination.

The running-application observer must stay quiet before policy changes. The
Target acknowledges switching from regular to accessory and back to regular.
For each transition, the Host verifies a fresh SDK invalidation, the expected
AppKit activation policy for the same PID, and the corresponding regular label
removal or return. An independent AppKit membership observer detects any
workspace membership change during this probe.

After the Target exits, the Host reads its installed `CFBundleDisplayName` and
native icon through the same fixture registration lookup. After dropping the
resource owner, it renders the AppKit image returned for the owned bundle path.
An injected workspace and its private notification center exercise scoped cache
invalidation, observer removal, and resource ownership.

## Run with VM Runner

Use [VM Runner local verification](https://github.com/naviapps/vm-runner/blob/main/docs/LOCAL-VERIFICATION.md)
with an owned Tart profile, a logged-in GUI user, Xcode developer tools, Python 3,
and an available execution lease. Build for the guest architecture on the host,
then transfer the two binaries and their source and hash records to the offline
guest. The example targets an arm64 guest and runs the full acceptance.

Set `sdk` to the absolute path of a clean SDK checkout at the revision under test,
and `fixture_archive` to an absolute output path outside the checkout. The runner
builds with a macOS 26.0 deployment target.

```sh
set -e
cd "$sdk"
stage=$(/usr/bin/mktemp -d)
trap '/bin/rm -rf "$stage"' EXIT
python3 -B -m vm_runner.workspace_snapshot "$sdk" > "$stage/source-snapshot.json"
snapshot_sha256=$(python3 -c '
import json, sys
with open(sys.argv[1]) as f:
    snapshot = json.load(f)
if snapshot["dirty"]:
    sys.exit("Use a clean SDK checkout")
print(snapshot["snapshotSha256"])
' "$stage/source-snapshot.json")
MISE_SKILLS_AUTO_SYNC=false CARGO_BUILD_TARGET=aarch64-apple-darwin \
  CARGO_TARGET_DIR="$stage/build" mise exec -- python3 -B \
  fixtures/acceptance/macos/acceptance.py --build-only
python3 -B -m vm_runner.workspace_snapshot "$sdk" > "$stage/after-build.json"
/usr/bin/cmp "$stage/source-snapshot.json" "$stage/after-build.json"
for binary in desktop-applications-macos-host desktop-applications-macos-target; do
  /bin/cp "$stage/build/aarch64-apple-darwin/debug/$binary" "$stage/"
done
(
  cd "$stage"
  /usr/bin/shasum -a 256 desktop-applications-macos-host \
    desktop-applications-macos-target source-snapshot.json > SHA256SUMS
  COPYFILE_DISABLE=1 /usr/bin/tar -cf "$fixture_archive" \
    desktop-applications-macos-host desktop-applications-macos-target source-snapshot.json SHA256SUMS
)
fixture_sha256=$(/usr/bin/shasum -a 256 "$fixture_archive" | /usr/bin/cut -d ' ' -f 1)
```

Set `config` to the reviewed VM Runner configuration and `results` to a directory
outside the SDK and controller state. VM Runner verifies the source snapshot
before acquiring the lease and records the archive hash as command input. In
the guest, the command checks both binaries and compares their captured source
to VM Runner's source identity.

```sh
vm-runner --config "$config" verify-workspace macos-26 \
  --workspace "$sdk" --results "$results" \
  --expect-snapshot-sha256 "$snapshot_sha256" \
  --guest-offline --guest-stdin "$fixture_archive" \
  -- /bin/sh -ec '
    stage=$(/usr/bin/mktemp -d)
    trap '\''/bin/rm -rf "$stage"'\'' EXIT
    /bin/cat > "$stage/fixture.tar"
    printf "%s  %s\n" "$1" "$stage/fixture.tar" | /usr/bin/shasum -a 256 -c -
    /usr/bin/tar -xf "$stage/fixture.tar" -C "$stage"
    (cd "$stage" && /usr/bin/shasum -a 256 -c SHA256SUMS)
    /usr/bin/python3 -c '\''
import json, os, sys
with open(sys.argv[1]) as f:
    source = json.load(f)
if source["snapshotSha256"] != sys.argv[2] or source["dirty"] or (
    source["commit"], source["contentSha256"]
) != (os.environ["VM_RUNNER_SOURCE_COMMIT"], os.environ["VM_RUNNER_SOURCE_FINGERPRINT"]):
    sys.exit("Fixture archive does not match the captured workspace")
'\'' "$stage/source-snapshot.json" "$2"
    /bin/cp "$stage/source-snapshot.json" "$stage/SHA256SUMS" "$VM_RUNNER_ARTIFACTS_DIR/"
    /usr/bin/sw_vers -productVersion
    /usr/bin/python3 -B fixtures/acceptance/macos/acceptance.py --binaries-dir "$stage"
  ' sdk-acceptance "$fixture_sha256" "$snapshot_sha256"
```

Keep `lease.json`, `vm.log`, `source-snapshot.json` and `SHA256SUMS` as evidence
of source inputs, native results and cleanup. Use `CARGO_BUILD_TARGET=x86_64-apple-darwin`
and the matching build directory for an x86_64 guest.
