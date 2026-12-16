import AppKit
import Foundation

struct ApplicationManagerDependencies {
  private(set) var usesNativeQueries = false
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
  static func live() -> Self {
    Self(
      usesNativeQueries: true,
      installedApplicationURL: { workspace, bundleIdentifier in
        NativeApplicationRuntime.installedApplicationURL(
          in: workspace, bundleIdentifier: bundleIdentifier)
      },
      installedApplicationURLs: { workspace, bundleIdentifier in
        NativeApplicationRuntime.installedApplicationURLs(
          in: workspace, bundleIdentifier: bundleIdentifier)
      },
      requestConfiguredApplicationOpening: { workspace, url, configuration, completion in
        NativeApplicationRuntime.requestOpening(
          in: workspace, at: url, configuration: configuration, completion: completion)
      }
    )
  }
}
