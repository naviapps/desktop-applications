# DesktopApplications

Application identity, discovery and lifecycle SDK with native Rust adapters for
macOS and Windows and a C interface on macOS.

Rust owns identifier normalization, recorded process validation, macOS discovery,
configured opening, workspace observation, bundle display names, and bounded
resource-cache decisions. Native Rust adapters own OS application resources and effects. Hosts own
application selection, product policy, permission prompts, persistence and UI.
Window control belongs to
[WindowManagement](https://github.com/naviapps/window-management); URL, file,
Shortcuts and action plans belong to
[DesktopActions](https://github.com/naviapps/desktop-actions).

## Install from Rust or C

The public `desktop-applications` crate requires Rust 1.99 or later and the
target platform linker. Select `desktop-applications-macos` from the same Git
revision to query AppKit directly on macOS 26 or later. Replace the placeholder with a full
published commit:

```toml
[dependencies]
desktop-applications = { git = "https://github.com/naviapps/desktop-applications.git", rev = "<FULL_PUBLISHED_COMMIT_SHA>" }
desktop-applications-macos = { git = "https://github.com/naviapps/desktop-applications.git", rev = "<FULL_PUBLISHED_COMMIT_SHA>" }
```

The [macOS crate](crates/macos/src/lib.rs) returns owned application snapshots,
supports lightweight frontmost identifier queries, and accepts an explicit
AppKit workspace for queries, observation, and configured opening.

For C on macOS 26 or later, generate the XCFramework with
`mise run prepare-native`, then install `CDesktopApplications.framework` from
`Artifacts/CDesktopApplications.xcframework/macos-arm64_x86_64`, preserving its
framework symlinks and retained notices. Include
`<CDesktopApplications/desktop_applications.h>` and use Clang from the macOS
developer tools. Set `framework_dir` to the absolute directory containing the
installed framework:

```sh
xcrun clang -std=c17 -mmacosx-version-min=26.0 consumer.c \
  -F "$framework_dir" -framework CDesktopApplications \
  -Xlinker -rpath -Xlinker "$framework_dir" -o consumer
```

Keep the header and binary from the same SDK revision. The C client consumes
that framework and does not need Rust or a source checkout.

## C ownership and failures

The [Rust FFI](crates/ffi/src/lib.rs) defines ABI 22 and generates
`desktop_applications.h`. Keep headers and native binaries from one SDK build.
Arguments use typed views. Input views remain readable for the duration of the
call and share an 8 MiB bound per operation. Bundle paths use raw filesystem
bytes. Other strings use UTF-8.

`desktop_applications_bundle_launch_plan`, `desktop_applications_bundle_metadata`,
`desktop_applications_bundle_installed_name`, `desktop_applications_bundle_selected` and
`desktop_applications_bundle_probe`
supply borrowed views to synchronous visitors. Copy any retained values inside
the visitor. Bundle reads use the selected path and only run on macOS. The launch
plan, display-name admission, and registration fallback are platform-independent.

`desktop_applications_normalize_identifier` returns the byte range of the
normalized identifier within the caller's UTF-8 input.
`desktop_applications_validate_target` takes two typed process views and
returns a validation status.

The [macOS query functions](crates/ffi/src/macos.rs) visit borrowed AppKit
objects synchronously. Retain an object inside the visitor to keep using it
after the call. `desktop_applications_macos_application_snapshot` visits recorded
values for a supplied application. Copy its strings inside the visitor. Call
workspace queries on the main thread with the workspace kept alive.
`desktop_applications_macos_visit_bundle_info` reads metadata from a borrowed
file URL. It resolves the display name and launch target for a selection and
supports identifier-only reads for installed icons.

The [macOS instance functions](crates/ffi/src/macos_instance.rs) return an owned
record for rechecking a running process. Keep the record alive while rechecking
or reading its metadata and destroy it once. The
[control functions](crates/ffi/src/macos_control.rs) run on the main thread and
use the retained application from the validation step to request the effect.

[Lifecycle observation](crates/ffi/src/macos_events.rs) registers the selected
events synchronously from the supplied workspace. Copy snapshot strings during
delivery. Resource observation uses the same token to deliver a recorded bundle
identifier or a global change on the main queue from the supplied notification
centers. Copy the identifier during delivery.
[macOS resource lookups](crates/ffi/src/macos_resources.rs) use an owned resource
handle for a supplied workspace. Create, query, invalidate and destroy it on the
main thread. Copy the display name or retain the `NSImage` during the synchronous
visitor callback. Destroy the handle once to remove its observers and release
cached resources.
[Running-application observation](crates/ffi/src/macos_running_changes.rs) signals
membership and activation-policy invalidation. Subscribe before the first read.
Use `desktop_applications_macos_visit_regular_application_labels` with the token
to reconcile observations and read current regular applications in workspace
order from the same membership list. Pass a workspace and a null token for a
one-time query. Each label contains the recorded bundle identifier and display
name of a live process. Copy the UTF-8 fields during delivery. Hosts choose how
to sort or deduplicate the rows. Read, reconcile or cancel on the main thread,
outside the invalidation callback. Cancel each token once. The native observer
releases the caller's context after its final possible use.

[Configured opening](crates/ffi/src/macos_opening.rs) resolves the target on
the main thread and visits its validated URL and configuration synchronously.
Retain those objects during the visit if dispatching later. The separate
main-thread dispatch hands the configuration to AppKit. The completion may run
on another thread, and its context stays owned until AppKit releases the block.
Use an [opening request gate](crates/ffi/src/macos_opening_request.rs) when the
host needs a cancellable wait. Begin before dispatch and proceed when begin
returns one. Forward the AppKit callback to the gate and keep the gate alive
through all participating calls. Cancellation and completion can race on any
thread. The winner delivers one result and releases the wait context even if
AppKit still retains the dispatch context.
The [macOS text visitor](crates/ffi/src/macos.rs) also exposes the default
application search directories in lookup order.

Keep an independent resource-cache owner alive for all its queries;
destroy it only with exclusive ownership and no concurrent/live queries. Resolve receives borrowed UTF-8 views and returns a
generation and an optional retired generation directly. Invalidate writes retired
generations into a caller buffer of at least
`desktop_applications_resource_cache_capacity()` elements. Resolve admits at most
8 MiB of UTF-8 across its fields. Invalidate accepts a null identifier to clear the
cache. Rejected inputs or insufficient output capacity leave the cache intact.
Detach retained values before releasing objects whose destructors may reenter
the adapter. `desktop_applications_resource_cache_check_load` validates or
admits a generation and returns its status directly. The [macOS C client](fixtures/consumers/c/main.c)
exercises these contracts. `desktop_applications_bundle_can_open` checks an
absolute bundle path and optional UTF-8 bundle identifier without opening the app.

Rust clients construct a borrowed `ApplicationResourceIdentity` and use
`ApplicationResourceCache::resolve`, `invalidate` and `check_load`. Ready hits
reuse their generation without copying the installation key.

## Windows usage

Add `desktop-applications-windows` from the same pinned Git revision as
`desktop-applications`. Use `running_applications`, `foreground_application` or
`application` to obtain a fresh process snapshot. The Windows adapter rechecks
the process creation time and application identity before activation or termination.

When migrating from the ABI 5 Windows DLL, use the Rust adapter's `launch`,
`activate` and `terminate` functions for effects. For lifecycle events, capture
a baseline using `ObservationSampler::sample`, then advance an
`ApplicationObservation` with subsequent samples. `ApplicationEventSelector`
filters the events, and the Rust owner manages the lifetime of the baseline and
sampler. See the [owned Windows fixture](fixtures/acceptance/windows/src/acceptance.rs)
for an end-to-end example.

## Development and validation

Use the [pinned Rust toolchain](rust-toolchain.toml) and a host linker for
source checks. For the full macOS check, use macOS 26 or later with Xcode
developer tools and mise 2026.10.15 or later. Set `DEVELOPER_DIR` to select Xcode
when needed. Review the [mise configuration](mise.toml), then prepare the tools
and both macOS Rust targets from the repository root:

```sh
mise trust mise.toml
mise install
mise exec -- rustup target add aarch64-apple-darwin x86_64-apple-darwin
mise exec -- cargo fetch --locked
mise run check
```

`mise run check` runs Rust formatting, Clippy and workspace tests, followed by
native framework preparation, shared lint and C header validation. Mise selects
the public SDK Tooling revision in [`sdk-tooling.toml`](sdk-tooling.toml).
Use `mise run check-source` for source changes and `mise run check-bindings`
for the macOS framework and C bindings.

The [SDK workflow](.github/workflows/check.yml) runs the source and binding
checks on macOS 26 and the Rust workspace tests on Windows x64. See
[native acceptance](#native-acceptance) for checks that exercise desktop effects.

### Distribution validation

Run `mise run check-distribution` on macOS to test the
[distribution drivers](distribution) and exercise the installed Rust and C clients.

Maintainers can run distribution checks in SDK Tooling for a reviewed commit on
`main`. The `[distribution]` section of [`sdk-tooling.toml`](sdk-tooling.toml)
selects the platform checks. The workflow archives the verified macOS framework
and the Windows x64 acceptance evidence with their receipts.

```sh
gh workflow run check-sdk-distribution.yml -R naviapps/sdk-tooling \
  -f sdk=desktop-applications -f "revision=$(git rev-parse HEAD)"
```

To exercise the installed Rust and C clients locally, run the following from a
clean committed checkout on owned macOS:

```sh
mise run prepare-native
mise run sdk-tooling -- rust-c-consumers
```

The [Rust Git client](fixtures/consumers/rust/src/main.rs)
resolves a fresh lock from the exact SDK commit through an owned local Git mirror.
Its independent Cargo cache may fetch registry crates separately from the workspace
fetch. The [C client](fixtures/consumers/c/main.c)
compiles against a copy of the generated framework and notices. Both exercise
synthetic normalization, stale-target rejection, cache invalidation and passive
AppKit discovery for the current process. A shallow checkout needs a complete local
mirror or bundle. Run `mise run sdk-tooling -- rust-c-consumers --git-source <path>`
to use that source.

### Native acceptance

Use the [owned macOS fixture guide](fixtures/acceptance/macos/README.md)
for application lifecycle, resources, and opening cancellation.

On an owned, isolated Windows x64 or Windows 11 ARM64 worker, use native Python,
Rust and MSVC with the `x86_64-pc-windows-msvc` Rust target and MSVC libraries.
Review [`mise.toml`](mise.toml), then install the pinned Python and uv
from the SDK root.

```powershell
mise trust mise.toml
mise install python uv
mise run --skip-tools sdk-tooling -- python -m distribution.verify_windows
```

A pre-provisioned worker can run the same fixture through
`python -I -B "$tooling/ci/run_sdk_tooling.py" python -m distribution.verify_windows`.
Set `$tooling` to a checkout of the revision pinned in `sdk-tooling.toml`.

The gate runs locked Rust x64 tests and Clippy, then checks application discovery,
observation and termination with an owned Win32 child. Run it from a clean
committed checkout or an exact source capture. The resulting
`desktop-applications-windows-*` directory holds the acceptance receipt and
fixture evidence in the configured VM Runner artifact directory, the hosted
runner's `sdk-acceptance` directory, or `.native-build` for a local run.

### Native artifacts and notices

`mise run prepare-native` verifies and reuses a matching framework or regenerates it
under the ignored `Artifacts/` directory. It generates the C header and module
map before packaging. Source checks compare them with the bundled copies. The
`[native]` section of [`sdk-tooling.toml`](sdk-tooling.toml) declares the native
framework policy.

```sh
mise run prepare-native
mise run sdk-tooling -- xcframework --verify
```

The builder verifies source inputs, locked dependency bytes and notices, exports,
deployment target and packaged output hashes. The distribution check archives the
generated framework with `Artifacts/native-build.json` for its verified source.

The build gathers registry notices from the archives pinned in `Cargo.lock`.
Dependency-specific originals live under `ThirdParty/`, including the
[objc2 MIT notice](https://github.com/madsmtm/objc2/blob/ee9a7ada2131f5944b8750428e265c15632f2a19/LICENSE-MIT.txt).
The pinned SDK Tooling package provides the Rust runtime notices and provenance for the release in
`rust-toolchain.toml`. The build verifies the standard library HTML from the
selected compiler against that provenance.
The framework includes the original notice bodies in `Resources/ThirdPartyNotices.txt`.

### Repository layout

`crates/` contains the Rust SDK and C bindings. `fixtures/consumers/` holds
standalone Rust and C clients. `fixtures/acceptance/` contains owned native
fixtures, and `distribution/` contains the distribution checks.

## License

This project is available under the [MIT License](LICENSE). See [native artifacts
and notices](#native-artifacts-and-notices) for dependency notices.
