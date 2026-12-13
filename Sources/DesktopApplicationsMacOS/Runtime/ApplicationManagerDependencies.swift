import AppKit
import Foundation

struct ApplicationBundleInfo: Sendable, Equatable {
  let packageType: String?
  let executableURL: URL?
}

struct ApplicationManagerDependencies {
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
  private(set) var requestOpening: @MainActor @Sendable (NSWorkspace, URL) -> Bool = { _, _ in false
  }
  private(set) var requestConfiguredApplicationOpening:
    @MainActor @Sendable (
      _ workspace: NSWorkspace,
      _ url: URL,
      _ configuration: NSWorkspace.OpenConfiguration,
      _ completion: @escaping @Sendable (Bool) -> Void
    ) -> Void = { _, _, _, completion in completion(false) }
  private(set) var fileExists: @MainActor @Sendable (URL) -> Bool = Self.defaultFileExists
  private(set) var directoryExists: @MainActor @Sendable (URL) -> Bool = Self.defaultDirectoryExists
  private(set) var executableFileExists: @MainActor @Sendable (URL) -> Bool = Self
    .defaultExecutableFileExists
  private(set) var applicationBundleInfo: @MainActor @Sendable (URL) -> ApplicationBundleInfo? =
    Self.defaultApplicationBundleInfo
  private(set) var eventSource: @MainActor @Sendable (NSWorkspace) -> any ApplicationEventSource = {
    _ in InertApplicationEventSource()
  }

  static func live() -> Self {
    Self(
      allRunningApplications: { $0.runningApplications },
      currentApplication: {
        NSRunningApplication.current
      },
      runningApplication: { processIdentifier in
        NSRunningApplication(processIdentifier: processIdentifier)
      },
      runningApplications: { bundleIdentifier in
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
      },
      frontmostApplication: { workspace in
        workspace.frontmostApplication
      },
      installedApplicationURL: { workspace, bundleIdentifier in
        workspace.urlForApplication(withBundleIdentifier: bundleIdentifier)
      },
      installedApplicationURLs: { workspace, bundleIdentifier in
        workspace.urlsForApplications(withBundleIdentifier: bundleIdentifier)
      },
      requestOpening: { workspace, url in
        workspace.open(url)
      },
      requestConfiguredApplicationOpening: { workspace, url, configuration, completion in
        workspace.openApplication(at: url, configuration: configuration) { application, error in
          completion(application != nil && error == nil)
        }
      },
      eventSource: { workspace in
        WorkspaceApplicationEventSource(workspace: workspace)
      }
    )
  }

  private static func defaultFileExists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
  }

  private static func defaultDirectoryExists(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
      return false
    }
    return isDirectory.boolValue
  }

  private static func defaultExecutableFileExists(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
      return false
    }
    guard !isDirectory.boolValue else { return false }
    return FileManager.default.isExecutableFile(atPath: url.path)
  }

  private static func defaultApplicationBundleInfo(_ url: URL) -> ApplicationBundleInfo? {
    guard let bundle = Bundle(url: url) else { return nil }
    return ApplicationBundleInfo(
      packageType: bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String,
      executableURL: bundle.executableURL
    )
  }
}
