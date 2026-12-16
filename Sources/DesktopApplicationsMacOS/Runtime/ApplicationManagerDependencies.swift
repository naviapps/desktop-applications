import AppKit
import DesktopApplications
import Foundation

struct ApplicationManagerDependencies {
  private(set) var usesNativeQueries = false
  private(set) var allRunningApplications:
    @MainActor @Sendable (NSWorkspace) -> [NSRunningApplication] = { _ in [] }
  private(set) var currentApplication:
    @MainActor @Sendable () -> (any ApplicationManagerRunningApplication)? = { nil }
  private(set) var runningApplication:
    @MainActor @Sendable (pid_t) -> (any ApplicationManagerRunningApplication)? = { _ in nil }
  private(set) var runningApplications:
    @MainActor @Sendable (String) -> [any ApplicationManagerRunningApplication] = { _ in [] }
  private(set) var frontmostApplication:
    @MainActor @Sendable (NSWorkspace) -> (any ApplicationManagerRunningApplication)? = { _ in nil }
  private(set) var installedApplicationURL: @MainActor @Sendable (NSWorkspace, String) -> URL? = {
    _, _ in nil
  }
  private(set) var installedApplicationURLs: @MainActor @Sendable (NSWorkspace, String) -> [URL] = {
    _, _ in []
  }
  private(set) var requestConfiguredApplicationOpening:
    @MainActor @Sendable (
      _ workspace: NSWorkspace,
      _ url: URL,
      _ configuration: NSWorkspace.OpenConfiguration,
      _ completion: @escaping @Sendable (Bool) -> Void
    ) -> Void = { _, _, _, completion in completion(false) }
  private(set) var pathIsDirectory: @MainActor @Sendable (URL) -> Bool? =
    ApplicationBundleResolver.pathIsDirectory
  private(set) var canOpenBundle: @MainActor @Sendable (URL, String?) -> Bool =
    ApplicationBundlePolicy.canOpenBundle(_:expectedIdentifier:)
  private(set) var eventNotificationCenter:
    @MainActor @Sendable (NSWorkspace) -> NotificationCenter? =
      { _ in nil }

  static func live() -> Self {
    Self(
      usesNativeQueries: true,
      currentApplication: { NativeApplicationRuntime.currentApplication() },
      runningApplication: { NativeApplicationRuntime.runningApplication(processIdentifier: $0) },
      installedApplicationURL: { workspace, bundleIdentifier in
        NativeApplicationRuntime.installedApplicationURL(
          in: workspace, bundleIdentifier: bundleIdentifier)
      },
      installedApplicationURLs: { workspace, bundleIdentifier in
        NativeApplicationRuntime.installedApplicationURLs(
          in: workspace, bundleIdentifier: bundleIdentifier)
      },
      requestConfiguredApplicationOpening: { workspace, url, configuration, completion in
        workspace.openApplication(at: url, configuration: configuration) { application, error in
          completion(application != nil && error == nil)
        }
      },
      eventNotificationCenter: { $0.notificationCenter }
    )
  }

}
