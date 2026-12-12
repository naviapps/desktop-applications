# DesktopApplications

Application identity, discovery and lifecycle SDK for Rust, Swift, C and .NET.

Rust owns identifier normalization, recorded process validation, lifecycle
reconciliation and bounded resource-cache decisions. Native adapters own OS
application resources and effects. Hosts own application selection, product
policy, permission prompts, persistence and UI. Window control belongs to
[WindowManagement](https://github.com/naviapps/window-management); URL, file,
Shortcuts and action plans belong to
[DesktopActions](https://github.com/naviapps/desktop-actions).

## Documentation

| Need                                                     | Guide                                                      |
| -------------------------------------------------------- | ---------------------------------------------------------- |
| Swift shared values and cache API                        | [DesktopApplications guide](docs/swift.md)                 |
| AppKit discovery, opening and lifecycle API              | [DesktopApplicationsMacOS guide](docs/swift-macos.md)      |
| C result buffers and failures                            | [C ownership and failures](#c-ownership-and-failures)      |
| .NET installation and Windows usage                      | [.NET guide](bindings/dotnet/README.md)                    |
| Contributor setup, checks, native artifacts and CI scope | [Development and validation](#development-and-validation)  |
| Owned macOS lifecycle and cancellation acceptance        | [macOS fixture guide](fixtures/acceptance/macos/README.md) |

## Install from Swift

Check out the SDK at a reviewed full commit and generate its XCFramework with
`mise exec -- make prepare-native`. First prepare the tools and Cargo dependencies
in [development and validation](#development-and-validation).

A consumer can select `DesktopApplications` and `DesktopApplicationsMacOS` from
that local checkout. The following `Package.swift` assumes sibling directories.

```swift
// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "ApplicationClient",
  platforms: [.macOS(.v26)],
  dependencies: [
    .package(path: "../desktop-applications")
  ],
  targets: [
    .executableTarget(
      name: "ApplicationClient",
      dependencies: [
        .product(name: "DesktopApplications", package: "desktop-applications"),
        .product(name: "DesktopApplicationsMacOS", package: "desktop-applications"),
      ])
  ]
)
```

The package has no Swift package dependencies. Supply the executable's source
under `Sources/ApplicationClient/`, then run `swift build`. Choose a newer accepted
full revision when updating the SDK.

Existing remote SwiftPM pins can continue to use revisions that carry the
framework, including `899378d12652b51afbbeb67b223a93bb6940b50b`.

## Install from Rust or C

The public `desktop-applications` crate requires Rust 1.99 or later and the
target platform linker. It uses Serde and does not link the SDK's C framework
or build a native discovery adapter. Replace the placeholder with a full
published commit:

```toml
[dependencies]
desktop-applications = { git = "https://github.com/naviapps/desktop-applications.git", rev = "<FULL_PUBLISHED_COMMIT_SHA>" }
```

For C on macOS 26 or later, generate the XCFramework with
`mise exec -- make prepare-native`, then install `CDesktopApplications.framework` from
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

The [Rust FFI](crates/ffi/src/lib.rs) defines ABI 4 and generates `desktop_applications.h`.
Keep headers, managed bindings and native binaries from one SDK build. JSON inputs
are UTF-8, at most 8 MiB, and must remain readable for their declared
lengths; a null/length check cannot establish arbitrary pointer validity.

`desktop_applications_query` returns an owned result buffer, or a null pointer
when no result owner can be returned. Null indicates rejected null or oversized
input, or a caught native panic. It is not a typed application rejection. A
nonnull result contains either a `value` or an `error` JSON property. Windows
operation results additionally carry a `result` or `failure` inside `value`, as used by the [.NET adapter](bindings/dotnet/README.md).

Use `desktop_applications_observation_start`, `desktop_applications_observation_poll`
and `desktop_applications_observation_destroy` for Windows lifecycle sampling.
Start captures an independent baseline and returns an owner or an owned failure
buffer. Poll returns an owned buffer containing only lifecycle events. These calls
replace the ABI 2 snapshot operation 16. Portable reconciliation remains operation 3.
Windows Rust samplers use `ObservationSampler::sample` for reusable sampling;
`ApplicationEventSelector` now owns its selection and requires no lifetime parameter.

`desktop_applications_buffer_data` borrows bytes from its result owner. Copy them
before calling `desktop_applications_buffer_free`, and free each nonnull owner
exactly once. Keep an independent resource-cache owner alive for all its queries;
destroy it only with exclusive ownership and no concurrent/live queries. Resolve receives borrowed UTF-8 views and returns a
generation and an optional retired generation directly. Invalidate writes retired
generations into a caller buffer of at least
`desktop_applications_resource_cache_capacity()` elements. Resolve admits at most
8 MiB of UTF-8 across its fields. Invalidate accepts a null identifier to clear the
cache. Rejected inputs or insufficient output capacity leave the cache intact.
Detach retained values before releasing objects whose destructors may reenter
the adapter. `desktop_applications_resource_cache_check_load` validates or
admits a generation and returns its status directly. Cache operations replace
the ABI 3 JSON cache query. The [C client](fixtures/consumers/c/main.c) exercises
these contracts on macOS and Windows.

Rust clients construct a borrowed `ApplicationResourceIdentity` and use
`ApplicationResourceCache::resolve`, `invalidate` and `check_load`. Ready hits
reuse their generation without copying the installation key.

## Swift usage

AppKit adapters are main-actor isolated. Read a fresh snapshot before selecting a
process operation; an accepted OS request does not guarantee its eventual effect.

```swift
import DesktopApplications
import DesktopApplicationsMacOS

@MainActor
func frontmostApplicationName() -> String? {
  ApplicationManager().frontmostApplication()?.displayName
}
```

Configured opening uses `try await` and throws `CancellationError` when
cancellation wins; a dispatched OS launch may still complete. Handle cancellation
separately from typed `ApplicationRequestResult` failures. The
[macOS API guide](docs/swift-macos.md)
explains opening, subscriptions and resource lookup.

## Install from .NET

See the [NuGet guide](bindings/dotnet/README.md#install-and-load-native-assets)
for package installation and a portable first call. It also covers
[Windows applications](bindings/dotnet/README.md#query-windows-applications)
and the managed resource APIs.

## Development and validation

Run checks from the SDK root. For Swift, select full Xcode with Swift 6.3 or
newer on macOS 26 or later. Set `DEVELOPER_DIR` if you have multiple versions.
Run `make test` to prepare the XCFramework and test Swift.

For Rust core changes, install the pinned Rust toolchain and a host linker, then
run `cargo test --locked -p desktop-applications`. [Rust toolchain](rust-toolchain.toml)

The full macOS check combines Swift, Rust and .NET 10. Use mise 2026.10.15 or
later. Review the [mise configuration](mise.toml), then install the pinned tools
and both macOS Rust targets before fetching the locked Cargo dependencies.

```sh
mise trust mise.toml
mise install
mise exec -- rustup target add aarch64-apple-darwin x86_64-apple-darwin
mise exec -- cargo fetch --locked
mise exec -- make check
```

`make check` runs lint, Rust workspace tests (including the Windows fixture), managed
MSTest cases, strict Swift tests and a standalone SwiftPM consumer. Mise selects
the public SDK Tooling revision in [`sdk-tooling.toml`](sdk-tooling.toml).

The [SDK workflow](.github/workflows/check.yml) runs the same Swift tests and
standalone consumer on macOS 26 and 27. The Windows x64 job runs the Rust
workspace tests and the .NET binding tests against a DLL built from source.

### Focused checks and consumers

| Command from the repository root  | Evidence                                                   |
| --------------------------------- | ---------------------------------------------------------- |
| `mise exec -- make lint`          | Owned-source formatting and semantic lint                  |
| `mise exec -- make test-rust`     | Rust workspace tests, including the Windows fixture        |
| `mise exec -- make test-managed`  | Managed API contracts                                      |
| `mise exec -- make test-consumer` | Strict build and execution of the external SwiftPM fixture |

The .NET test project restores its pinned MSTest SDK from its test-only
NuGet configuration. The `DesktopApplicationsNativeLibrary` MSBuild property
copies a selected native library beside the managed output for source checks.
After `make test-managed`, rerun a named case from the built test project and
write a TRX report under its ignored output directory.

```sh
tests=bindings/dotnet/tests/DesktopApplications.Tests
mise exec -- dotnet run --no-build --configuration Release --project "$tests" -- \
  --filter 'FullyQualifiedName~BundleIdentifierNormalizesWhitespace' \
  --report-trx --results-directory "$PWD/$tests/obj/TestResults"
```

Use `mise exec -- make format` to format owned source. The quality
commands skip native artifacts and the original notices under `ThirdParty/`.

`test-consumer` builds and runs `fixtures/consumers/swift` against a temporary
copy of the SDK, including its generated framework and notices. It checks both
products with synthetic identifiers, caches and process validation.

### Distribution validation

Run `mise exec -- make check-distribution` on macOS to test the
[distribution drivers](distribution) and run the [local NuGet checks](#local-nuget-checks).

Maintainers can run distribution checks in SDK Tooling for a reviewed commit on
`main`. The `[distribution]` section of [`sdk-tooling.toml`](sdk-tooling.toml)
selects the platform checks and NuGet package inputs. The workflow combines the
verified Windows x64 and macOS native assets into a single NuGet package. Independent consumers restore
and run the same package on both macOS architectures and on Windows x64.
Set `windows-on-arm=true` to add a Windows 11 ARM64 consumer of the x64 package.

```sh
gh workflow run check-sdk-distribution.yml -R naviapps/sdk-tooling \
  -f sdk=desktop-applications -f "revision=$(git rev-parse HEAD)"
```

To exercise the installed Rust and C clients locally, run the following from a
clean committed checkout on owned macOS:

```sh
mise exec -- make test-installed-consumers
```

The [Rust Git client](fixtures/consumers/rust/src/main.rs)
resolves a fresh lock from the exact SDK commit through an owned local Git mirror.
Its independent Cargo cache may fetch registry crates separately from the workspace
fetch. The [C client](fixtures/consumers/c/main.c)
compiles against a copy of the generated framework and notices. Both exercise
synthetic normalization, stale-target rejection and cache invalidation without
discovering or controlling applications. A shallow checkout needs a complete local
mirror or bundle. Run `mise run sdk-tooling -- rust-c-consumers --git-source <path>`
to use that source.

### Local NuGet checks

On macOS, `mise exec -- make test-nuget` tests the managed contracts and runs an
independent consumer against a temporary package from the verified framework.
To keep the accepted macOS ARM64 and x64 package and its SHA-256 receipt in
`.native-build/macos-packages/`, run:

```sh
mise exec -- make prepare-native
mise run sdk-tooling -- python -m distribution.nuget --retain-packages
```

Move the previous feed aside before regenerating it.
To pack all three runtimes locally, put the accepted Windows DLL and native
receipt for this source under `.native-build/windows/win-x64/`:

```sh
mise exec -- make prepare-native
mise run sdk-tooling -- distribution pack-nuget \
  --runtime osx-arm64 --runtime osx-x64 --runtime win-x64
mise run sdk-tooling -- nuget-consumer \
  .native-build/packages/NaviApps.DesktopApplications.0.1.0.nupkg
```

The packer verifies both native receipts and writes the combined package with its SHA-256 receipt.

### Native acceptance

Use the [owned macOS fixture guide](fixtures/acceptance/macos/README.md)
for application lifecycle and opening-cancellation acceptance.

On an owned, isolated Windows 11 ARM64 worker, use native ARM64 Python, Rust
and MSVC. Install the `x86_64-pc-windows-msvc` Rust standard library and the
x64 .NET SDK pinned in [`global.json`](global.json). Set `DOTNET_BIN` to its
absolute path. Review [`mise.toml`](mise.toml), then install the pinned Python,
uv and cbindgen from the SDK root:

```powershell
mise trust mise.toml
mise install python uv cargo:cbindgen
mise run --skip-tools sdk-tooling -- python -m distribution.verify_windows
```

A pre-provisioned worker with pinned `cbindgen` on PATH can run the same fixture
through `python -I -B "$tooling/ci/run_sdk_tooling.py" python -m distribution.verify_windows`.
Set `$tooling` to a checkout of the revision pinned in `sdk-tooling.toml`.

The gate builds Rust and C ABI tests, runs MSTest, exercises application
lifecycle with an owned x64 Win32 child, and verifies a clean `win-x64` NuGet
consumer. Run it from a clean committed checkout or an exact source capture.
With an artifact directory configured, `sdk-windows/win-x64` receives the
accepted Windows build and its receipt.

On an owned Windows x64 worker, add `--native-aot` to run the native executable
with JSON reflection disabled and check Shell resources for the fixture. The
hosted distribution workflow runs this check on Windows x64.

### Native artifacts and notices

`make prepare-native` verifies and reuses a matching framework or regenerates it
under the ignored `Artifacts/` directory. It generates the C header and module
map before packaging. Source checks compare them with the bundled copies. The
`[native]` section of [`sdk-tooling.toml`](sdk-tooling.toml) declares the native
framework policy.

```sh
mise exec -- make prepare-native
mise exec -- make native-verify
```

The builder verifies source inputs, locked dependency bytes and notices, exports,
deployment target and packaged output hashes. The distribution check archives the
generated framework with `Artifacts/native-build.json` for its verified source.

The framework retains verbatim notice bodies in `Resources/ThirdPartyNotices.txt`.
Original notices and Rust runtime provenance remain under `ThirdParty/`; NuGet
packages retain the original notice files. Local packaging does not publish to a feed.

### Repository layout

Rust crates live in `crates/`. Rust core integration tests own shared identity
and lifecycle behavior. Swift and .NET verify public value semantics, native data and error
decoding, resource ownership and adapter behavior.
Swift uses `Sources/` and `Tests/`; .NET uses `bindings/dotnet/src/` and
`bindings/dotnet/tests/`. Independent package consumers live in `fixtures/consumers/`.
The standalone native apps live in `fixtures/acceptance/`. The Rust workspace
includes the Windows x64 test target for the .NET acceptance driver. The scripts
for building and checking release packages live in `distribution/`.

## License

This project is available under the [MIT License](LICENSE). Third-party components
retain their original notices in [ThirdParty](ThirdParty).
