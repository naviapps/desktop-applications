# Owned macOS application acceptance

Run OS acceptance only in an owned isolated macOS GUI guest. Verify the minimum
supported runtime, macOS 26, separately from newer runtimes. The Host uses
the windowed Target app staged by the [acceptance script](acceptance.py), with a
unique bundle identifier and a temporary work root. It does not change permissions or settings.

Prepare the pinned tools using [development and validation](../../../README.md#development-and-validation)
and select full Xcode through `DEVELOPER_DIR` if needed. Generate the local
framework once with `mise run prepare-native`. From the repository root,
the deterministic state test runs without launching an application.

```sh
mise exec -- swift test \
  --filter ApplicationManagerOpeningCancellationTests/testCancellationBeforeBeginSkipsDispatchAndResumesOnceDespiteLateCallbacks \
  -Xswiftc -warnings-as-errors
```

Compile both native executables with the same strict flags as the guest run:

```sh
mise exec -- python3 -B fixtures/acceptance/macos/acceptance.py --build-only
```

The cancellation observer uses `@testable import` to wrap the live opening
dependency. Keep the default debug configuration, which enables testability.
Every observed callback comes from the Rust AppKit adapter. The observer
forwards it immediately.

In the owned guest, select the native cancellation case:

```sh
DESKTOP_APPLICATIONS_ACCEPTANCE_CASE=opening-cancellation \
  mise exec -- python3 -B fixtures/acceptance/macos/acceptance.py
```

Omit the case environment variable to run both cancellation and
lifecycle acceptance. No VM or provider command is part of this fixture.

The cancellation case cancels its own Swift task at the live adapter's dispatch
boundary, after the SDK has installed its continuation and cancellation handler.
It then dispatches the actual AppKit request and forwards its real callback
immediately. `CancellationError` must win within two seconds, and the later real
callback must leave that result unchanged. The SDK resolves the second launch
by name from the fixture directory. It must complete from its own AppKit callback,
and both receipts must identify distinct owned processes.
No target startup gate or assumption about AppKit callback timing is involved.
Deterministic unit tests separately cover late and duplicate callbacks, subsequent
request recovery, and cancellation/completion races. This native case does not
force the first callback to arrive while the second request is pending.

Success prints `Native macOS cancellation before a real late AppKit callback and
independent next launch passed.` Cleanup waits for dispatched callbacks, terminates
only processes matching the unique bundle identifier and staged bundle path, and
removes the cancellation data root. Each Target exits if its Host dies or its
bounded lifetime expires. The existing Python runner removes the staged app and
outer temporary work root.

## Run with VM Runner

Use [VM Runner local verification](https://github.com/naviapps/vm-runner/blob/main/docs/LOCAL-VERIFICATION.md)
with an owned Tart profile and an available execution lease. The profile needs a
logged-in GUI user, full Xcode and Python 3. The guest can run offline with a
framework produced and verified on the host.

Use a clean SDK checkout at the revision under test. If it needs a framework,
run `mise run prepare-native` first. The following command verifies a prepared
framework with the producer pinned in [`sdk-tooling.toml`](../../../sdk-tooling.toml).
Set `sdk` to the checkout's absolute path and `framework_archive` to an absolute
path outside it. TAR preserves the framework's internal symlinks. VM Runner's
ordinary source capture excludes the ignored `Artifacts/` directory.

```sh
set -e
cd "$sdk"
MISE_SKILLS_AUTO_SYNC=false mise run sdk-tooling -- xcframework --verify
COPYFILE_DISABLE=1 /usr/bin/tar -cf "$framework_archive" \
  Artifacts/CDesktopApplications.xcframework Artifacts/native-build.json
framework_sha256=$(/usr/bin/shasum -a 256 "$framework_archive" | /usr/bin/cut -d ' ' -f 1)
python3 -B -m vm_runner.workspace_snapshot "$sdk"
```

Check that the snapshot reports the requested commit and `dirty: false`, then use
its `snapshotSha256` as `snapshot_sha256`. Set `config` to the reviewed VM Runner
configuration and `results` to a directory outside the SDK and controller state.
VM Runner checks the snapshot before acquiring the lease and records the
framework archive's SHA-256 as command input.

```sh
vm-runner --config "$config" verify-workspace macos-26 \
  --workspace "$sdk" --results "$results" \
  --expect-snapshot-sha256 "$snapshot_sha256" \
  --guest-offline --guest-stdin "$framework_archive" \
  -- /bin/sh -ec '
    archive=$(/usr/bin/mktemp)
    /bin/cat > "$archive"
    printf "%s  %s\n" "$1" "$archive" | /usr/bin/shasum -a 256 -c -
    /usr/bin/tar -xf "$archive"
    /bin/rm -f "$archive"
    /bin/cp Artifacts/native-build.json "$VM_RUNNER_ARTIFACTS_DIR/"
    /usr/bin/sw_vers -productVersion
    DESKTOP_APPLICATIONS_ACCEPTANCE_CASE=opening-cancellation \
      /usr/bin/python3 -B fixtures/acceptance/macos/acceptance.py
  ' sdk-acceptance "$framework_sha256"
```

Keep the finished `lease.json`, `vm.log` and retained framework receipt as
evidence of the captured inputs, native result and cleanup.

## Lifecycle acceptance

The default run opens the owned Target by URL in accepting mode and by its bundle
identifier in refusing mode. The refusing case supplies the owned bundle through
a fixture workspace registration lookup. Both launches pass their caller's
configuration to live AppKit. The Host records launch and termination notifications
and rejects a deliberately stale creation token. A termination-only subscriber
receives the accepting Target's termination. Its consumer ends on cancellation
before the all-events subscriber records the refusing Target's lifecycle. The
fixture checks whether an accepted hide request makes the app hidden or AppKit
also refuses the request for the same visible app. It requests activation, whose
foreground effect depends on OS policy. A detached task rechecks the instance before and
after termination. The fixture verifies graceful termination in accepting mode,
continued execution after a graceful refusal, and forced termination of the
owned process.

After receiving the regular Target's startup receipt, the Host registers the C
running-application observer and checks for a quiet baseline. It writes one
command at a time under the temporary work root, and the Target acknowledges
switching from regular to accessory and restoring regular. For both transitions,
the Host must receive a new invalidation, observe the expected policy directly
through AppKit for the same PID, and see the matching removal or return in the
regular labels read with the C token. An independent AppKit workspace observer
fails the policy probe if a membership notification arrives during the
observation window. Each Target watches its Host PID and exits if the Host dies
or the bounded lifetime expires.

These native checks are separate from the deterministic Swift tests and package
consumption checks in [development and validation](../../../README.md#development-and-validation).
