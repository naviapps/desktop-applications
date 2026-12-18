# DesktopApplications

A Rust SDK for application identity, discovery and lifecycle on macOS and
Windows. The shared crate owns identifier normalization, process validation,
opening plans and resource cache policy. The platform adapters manage native
resources and effects. Hosts own application selection, permission prompts,
persistence and UI.

Window control belongs to [WindowManagement](https://github.com/naviapps/window-management).
URL, file, Shortcuts and action plans belong to
[DesktopActions](https://github.com/naviapps/desktop-actions).

## Installation

The SDK requires Rust 1.99 or later and the target platform linker. Pin the
shared crate and the platform adapter to the same full published Git commit.

```toml
[dependencies]
desktop-applications = { git = "https://github.com/naviapps/desktop-applications.git", rev = "<FULL_PUBLISHED_COMMIT_SHA>" }

[target.'cfg(target_os = "macos")'.dependencies]
desktop-applications-macos = { git = "https://github.com/naviapps/desktop-applications.git", rev = "<FULL_PUBLISHED_COMMIT_SHA>" }

[target.'cfg(windows)'.dependencies]
desktop-applications-windows = { git = "https://github.com/naviapps/desktop-applications.git", rev = "<FULL_PUBLISHED_COMMIT_SHA>" }
```

### Shared application state

The [shared crate](crates/core/src/lib.rs) normalizes identifiers and validates
an observed application against the recorded process identity. Construct a
borrowed `ApplicationResourceIdentity` and use
`ApplicationResourceCache::resolve`, `invalidate` and `check_load` to track
resource generations. Ready hits reuse their generation without copying the
installation key.

### macOS

The [macOS adapter](crates/macos/src/lib.rs) supports macOS 26 or later. It returns
owned application snapshots, offers lightweight frontmost identifier queries
and accepts the caller's AppKit workspace for discovery, observation and
configured opening.

`observe_application_events` registers selected lifecycle events and delivers
owned snapshots on the main queue. `RunningApplicationChanges` tracks workspace
membership and activation policy. Subscribe before the first read, then reconcile
and read labels on the main thread outside the invalidation callback. Labels
follow workspace order. Hosts choose how to sort or deduplicate them.

`ApplicationResources` owns the main-thread display-name and icon cache.
`RunningApplicationInstance` retains a running process for identity rechecks.
Use `resolve_application_opening` to validate a URL and configuration before
`request_application_opening` dispatches them to AppKit on the main thread.
`ApplicationOpeningRequest` arbitrates cancellation and asynchronous completion.

### Windows

The [Windows adapter](crates/windows/src/lib.rs) exposes `running_applications`,
`foreground_application` and `application` for fresh snapshots. It rechecks the
process creation time and application identity before activation or termination.
For lifecycle events, sample a baseline with `ObservationSampler::sample` and
advance an `ApplicationObservation` with subsequent samples.
`ApplicationEventSelector` filters the events. See the
[owned Windows fixture](fixtures/acceptance/windows/src/acceptance.rs) for an
end-to-end example.

## Development and validation

Use the [pinned Rust toolchain](rust-toolchain.toml), a host linker and
mise 2026.10.15 or later. On macOS, use the Xcode developer tools and set
`DEVELOPER_DIR` to select Xcode when needed. Review [mise.toml](mise.toml), then
run these commands from the repository root.

```sh
mise trust mise.toml
mise install
mise exec -- cargo fetch --locked
mise run check
```

`mise run check` combines Rust formatting, Clippy and workspace tests with shared
linting from `check-quality`. [`sdk-tooling.toml`](sdk-tooling.toml) pins the
public SDK Tooling revision. The [SDK workflow](.github/workflows/check.yml)
checks the Rust workspace on macOS 26 and Windows x64.

### Distribution validation

On macOS, run the distribution plan from a clean committed checkout.

```sh
mise run check-distribution
```

The [installed Rust client](fixtures/consumers/rust/src/main.rs) resolves a
fresh lock from the exact SDK revision through an independent Git mirror. It
checks identifier normalization, stale-target rejection, cache invalidation and
passive AppKit discovery for the current process. Its Cargo cache may fetch
public registry crates independently of the workspace. For a shallow checkout,
pass a complete local mirror or bundle to the consumer check.

For a standalone run, set `tooling` to a checkout of the SDK Tooling revision
pinned in `sdk-tooling.toml` and fetch the helper's locked dependencies first.

```sh
mise exec -- cargo fetch --locked --manifest-path "$tooling/crates/cargo-registry/Cargo.toml"
mise run sdk-tooling -- rust-c-consumers --language rust --git-source "$mirror"
```

Maintainers can dispatch the macOS and Windows distribution checks for a
reviewed commit on `main`. The `[distribution]` section of
[`sdk-tooling.toml`](sdk-tooling.toml) defines both plans. The Windows plan archives
acceptance evidence with its receipt.

```sh
gh workflow run check-sdk-distribution.yml -R naviapps/sdk-tooling \
  -f sdk=desktop-applications -f "revision=$(git rev-parse HEAD)"
```

### Native acceptance

Use the [owned macOS fixture guide](fixtures/acceptance/macos/README.md) for
application lifecycle, resources and opening cancellation.

On an owned, isolated Windows x64 or Windows 11 ARM64 worker, use native Python,
Rust and MSVC with the `x86_64-pc-windows-msvc` Rust target and MSVC libraries.
Review [`mise.toml`](mise.toml), then install the pinned Python and uv from the SDK
root.

```powershell
mise trust mise.toml
mise install python uv
mise run --skip-tools sdk-tooling -- windows-rust
```

A pre-provisioned worker can run the same fixture through
`python -I -B "$tooling/ci/run_sdk_tooling.py" windows-rust`. Set `$tooling` to a
checkout of the revision pinned in `sdk-tooling.toml`.

The gate runs locked Rust x64 tests and Clippy, then checks application discovery,
observation and termination with an owned Win32 child. Run it from a clean
committed checkout or an exact source capture. The `desktop-applications-windows-*`
directory holds the receipt with source and executable hashes. Find it in the
configured VM Runner artifact directory, the hosted runner's `sdk-acceptance`
directory, or `.native-build` for a local run.

## License

This SDK is available under the [MIT License](LICENSE). [`ThirdParty/`](ThirdParty/)
holds upstream notices, including the original
[App Runtime Kit license](ThirdParty/app-runtime-kit/LICENSE). The
[registry notice manifest](ThirdParty/registry-upstream-notices.json) records
the objc2 package archives and their source revisions.
