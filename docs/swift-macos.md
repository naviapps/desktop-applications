# Swift application discovery and lifecycle on macOS

AppKit application discovery, launch, control and lifecycle notifications.

The manager is main-actor isolated and owns native application resources. Rust
queries the supplied workspace, reads AppKit snapshots, registers observers, and
requests effects on the same application object it validated. The Swift adapter
provides asynchronous streams and opening. Hosts choose application filtering,
permission UX, persistence and product behavior. WindowManagement provides window
geometry and placement. DesktopActions handles URLs, folders and action plans.

Select a snapshot from `runningApplication(processIdentifier:)`,
`runningApplications(bundleIdentifier:)` or another query before calling
`activateApplication(_:)`, `hideApplication(_:)` or `terminateApplication(_:)`.
Snapshot control rechecks process creation metadata and the recorded identifier.
To activate the host itself, use `activateCurrentApplication()`. The result
reports whether AppKit accepted the request. The system and target app determine
the resulting foreground activation, termination and document saving.

Use `frontmostApplicationBundleIdentifier()` when only the bundle identifier is
needed. It checks for a live process and returns the recorded spelling without
loading the display name or launch token.

Use `RunningApplicationInstance.capture(processIdentifier:)` when another native
resource is associated with a process and the host needs to recheck the same
launched instance before using that resource. `capture` and `isCurrent()` can run
synchronously off the main actor. The token retains the AppKit application and
its exact launch date, and a missing launch date prevents capture. For foreground
ownership, `captureFrontmost()` and `isCurrentFrontmost()` sample the frontmost
application on the main actor. These checks do not activate an application, hold
focus, or make a later OS operation atomic.

Use `openApplication(at:expectedBundleIdentifier:configuration:)` to validate
and open the caller-selected installation. Pass `expectedBundleIdentifier` to
require a readable identifier matching the supplied spelling, including case
and whitespace. The request reads `Contents/Info-macos.plist` if present,
otherwise `Contents/Info.plist`, from a regular file up to 4 MiB. A missing or
different identifier returns `invalidApplicationBundleURL`. Rust checks the
fresh identifier and uses Foundation to check that the bundle declares type
`APPL` and resolves to an executable file. AppKit handles the subsequent
launch request.

Use `openRegisteredApplication(bundleIdentifier:configuration:)` to try the
preferred application and then the remaining registered installations in
order. It requires fresh bundle metadata matching the trimmed identifier
exactly, including case. Missing, invalid and duplicate registrations are
skipped. If no registration exists the request returns
`installedApplicationNotFound`; if every candidate is stale it returns the
first validation failure. A request dispatched to AppKit ends the search even
if AppKit rejects it.

Use `launchApplication(_:searchDirectories:)` for a user-selected path, name,
or bundle identifier. An input beginning with `~` or containing `/` selects a
path, with separate failures for a missing path, an existing item that is not
an `.app` directory, and a bundle that fails validation or opening. Other
inputs try the registered identifier first when they contain a period, and
search for an installed name first otherwise. Only an unresolved lookup
allows the other lookup. A stale registration, invalid resolved bundle, or
rejected request ends the search. The configuration activates the app and
permits substitution of a running application only for name or registry
lookup. Cancellation observed before returning the result ends the wait.
The Rust macOS adapter selects the lookup order, resolves and validates each
candidate, and sends the request through AppKit. Configured opening passes the
caller's `NSWorkspace.OpenConfiguration` through to AppKit.

Lifecycle streams register notification observers synchronously before returning.
Call `events()` for all lifecycle notifications or pass a set, such as
`events(lifecycles: [.launched])`, to observe specific kinds. An empty set ends
immediately without registering observers. Each event carries its lifecycle and
the recorded snapshot in `event.application`. Notifications received after
subscription buffer until consumed. Cancel the consuming task to remove the
observers. Subscribe before requesting an effect when its notification matters.

Use the [C running-application observer](../README.md#c-ownership-and-failures)
for a live picker of regular applications. Its invalidations cover workspace
membership and policy changes of already running apps. Subscribe before visiting
the initial labels with the token, then visit again after each invalidation.
The callback can run on any thread. Schedule the visit and cancel the token on
the main actor.

Application opening uses `try await` and throws `CancellationError`
when cancellation wins completion. An already cancelled task skips lookup,
validation and dispatch. Cancellation after dispatch ends the wait promptly;
AppKit may still complete the launch. The first callback or cancellation wins,
and subsequent callbacks are ignored. Do not infer that cancellation rejected the
launch or automatically retry it. Validation and OS rejection remain typed
`ApplicationRequestResult` failures; no implicit timeout is imposed.

The host selects the application URL before making the request.

```swift
import AppKit
import DesktopApplications
import DesktopApplicationsMacOS

@MainActor
func openSelectedApplication(_ applicationURL: URL) async throws(CancellationError)
  -> ApplicationRequestResult<ApplicationLaunchError>
{
  try await ApplicationManager().openApplication(
    at: applicationURL, configuration: NSWorkspace.OpenConfiguration())
}
```

## Native applications

The name-based installed application lookup searches the supplied directories in
order. The default locations come from the macOS Rust adapter. An explicit empty
list skips name-based lookup. A name containing U+0000 returns nil. Search
directories containing U+0000 are skipped before native path conversion.

## Display names and native icons

Swift `ApplicationResources` exposes the Rust macOS resource service on the
main actor. The service uses the supplied `NSWorkspace` for registered
installations, native `NSImage` icons and lifecycle observation. It selects the
first usable recorded name from matching running applications in native order,
skipping empty and whitespace-only names. It reads the current registered
installation when no running name is available.
`ApplicationBundleDisplayName.selectedInfo(at:)` reads the selected bundle URL
directly, even when another running or registered copy shares its identifier.
It returns the raw identifier, if present, and looks for `CFBundleDisplayName`,
then `CFBundleName`, then falls back to the file name. For each metadata key,
Rust uses the nonblank localized name from the strings file chosen by Foundation,
then tries the unlocalized value. The launch target for an `.app` preserves an
eligible dotted identifier and uses the selected path for an eligible undotted
identifier. Bundle registration, selection, filtering, sorting and fallback UI
symbols stay in the host.
If a registered installation disappears, installed resources return nil instead of
a file-name or generic file-icon fallback. When loading installed resources, a
readable bundle identifier that differs from the requested identifier also returns
nil. Running names still come from running metadata; reinstallation at the same
location is read afresh. The Rust reader shared by launch validation and installed
resources reads property-list metadata and localized strings from regular files
up to 4 MiB per file. Unavailable metadata falls back to the remaining name sources.

The native service resolves the registered URL on every installed lookup and
samples bundle, plist and localized-name file metadata. Installed resource lookup uses
`Contents/Info-macos.plist` when present and `Contents/Info.plist` otherwise.
Icon lookups use one plist read for the declared icon path and identifier check.
Installed name lookups select the name and validate the identifier from the same
base plist read, with localized names from the strings file selected by Foundation.
Rust observes launch, termination and locale changes on the main queue. Launch
and termination invalidate all cached variants for the reported bundle identifier.
A missing identifier or locale change clears the cache. Installed names read fresh
plist bytes on a cache miss because Foundation caches bundle dictionaries. Call
`invalidate(bundleIdentifier:)` after external edits that leave the metadata
unchanged. Omit the identifier to clear all resources. An invalid identifier
leaves cached resources intact. Icon variants
include application appearance. Invalidating a cache does not force a host view
to redraw or flush the operating system's own caches.

The host supplies fallback UI and redraw policy; the SDK returns nil when no
native resource is available.
