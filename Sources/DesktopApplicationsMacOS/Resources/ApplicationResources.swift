import AppKit
import CDesktopApplications
import DesktopApplications

/// Native display names and icons. Hosts own selection, ordering and fallback UI.
@MainActor
public final class ApplicationResources {
  public static let shared = ApplicationResources()

  private enum Resource {
    case displayName(String)
    case icon(NSImage)
  }
  private var cache = ApplicationResourceCache<Resource>()
  private let dependencies: ApplicationResourcesDependencies
  private var observation: OpaquePointer?

  public convenience init(workspace: NSWorkspace = .shared) {
    self.init(
      dependencies: .live(workspace: workspace),
      workspaceNotificationCenter: workspace.notificationCenter,
      localeNotificationCenter: .default)
  }

  init(
    dependencies: ApplicationResourcesDependencies,
    workspaceNotificationCenter: NotificationCenter? = nil,
    localeNotificationCenter: NotificationCenter? = nil
  ) {
    self.dependencies = dependencies
    guard NativeApplicationRuntime.isCompatible,
      workspaceNotificationCenter != nil || localeNotificationCenter != nil
    else { return }
    let context = Unmanaged.passRetained(ResourceObservationContext(resources: self)).toOpaque()
    observation = withExtendedLifetime((workspaceNotificationCenter, localeNotificationCenter)) {
      let workspace = workspaceNotificationCenter.map {
        UnsafeRawPointer(Unmanaged.passUnretained($0).toOpaque())
      }
      let locale = localeNotificationCenter.map {
        UnsafeRawPointer(Unmanaged.passUnretained($0).toOpaque())
      }
      return desktop_applications_macos_observe_resource_changes(
        workspace, locale, invalidateObservedResources, context,
        NativeApplicationRuntime.releaseObserverContext)
    }
  }

  isolated deinit { desktop_applications_macos_cancel_events(observation) }

  /// Reads the first nonblank name from matching running applications,
  /// then the current registered installation.
  public func displayName(forBundleIdentifier bundleIdentifier: String) -> String? {
    guard let identifier = try? ApplicationIdentifier(kind: .bundle, value: bundleIdentifier) else {
      return nil
    }
    let runningNames = dependencies.runningDisplayNames(identifier.value)
    if let name = ApplicationBundlePolicy.displayName(from: runningNames) { return name }
    let resource = resource(for: identifier, variant: "displayName") { url, info in
      dependencies.displayName(url, info).map(Resource.displayName)
    }
    guard case .displayName(let name) = resource else { return nil }
    return name
  }

  /// Returns an installation's native icon, or nil. Missing lookups are never cached.
  public func icon(forBundleIdentifier bundleIdentifier: String) -> NSImage? {
    guard let identifier = try? ApplicationIdentifier(kind: .bundle, value: bundleIdentifier) else {
      return nil
    }
    let appearance = NSApp?.effectiveAppearance.name.rawValue ?? "default"
    let resource = resource(for: identifier, variant: "icon:" + appearance, includeIcon: true) {
      url, _ in
      dependencies.icon(url).map(Resource.icon)
    }
    guard case .icon(let icon) = resource else { return nil }
    return icon
  }

  /// Clears every copy and variant of an identifier, or the entire cache.
  /// An invalid identifier leaves cached resources intact.
  /// Call after external resource edits that do not alter observed file metadata.
  public func invalidate(bundleIdentifier: String? = nil) {
    let identifier = bundleIdentifier.map {
      ApplicationIdentifier(recordedKind: .bundle, value: $0)
    }
    do {
      try cache.invalidate(identifier: identifier)
    } catch {
      // Only an explicit global invalidation can replace the cache wholesale.
      if identifier == nil { cache = ApplicationResourceCache() }
    }
  }

  private func resource(
    for identifier: ApplicationIdentifier, variant: String, includeIcon: Bool = false,
    load: (URL, ApplicationBundlePolicy.InstalledInfo) -> Resource?
  ) -> Resource? {
    guard let url = dependencies.installedApplicationURL(identifier.value) else {
      invalidate(bundleIdentifier: identifier.value)
      return nil
    }
    let probe = dependencies.resourceProbe(url, includeIcon)
    var detectedReplacement = false
    func loadRegisteredResource() -> Resource? {
      let info: ApplicationBundlePolicy.InstalledInfo
      if includeIcon, let probe {
        info = .init(bundleIdentifier: probe.bundleIdentifier)
      } else {
        info = dependencies.installedInfo(url, includeIcon)
      }
      if let current = info.bundleIdentifier, current != identifier.value {
        detectedReplacement = true
        return nil
      }
      return load(url, info)
    }
    defer {
      if detectedReplacement { invalidate(bundleIdentifier: identifier.value) }
    }

    guard let probe else {
      invalidate(bundleIdentifier: identifier.value)
      return loadRegisteredResource()
    }
    let variant =
      variant + ":" + Locale.current.identifier + ":"
      + Locale.preferredLanguages.joined(separator: ",")
    let identity = ApplicationResourceIdentity(
      identifier: identifier, location: url.standardizedFileURL.path, revision: probe.revision,
      variant: variant)
    do { return try cache.value(for: identity, load: loadRegisteredResource) } catch {
      return loadRegisteredResource()
    }
  }
}

@MainActor
private final class ResourceObservationContext {
  weak var resources: ApplicationResources?

  init(resources: ApplicationResources) {
    self.resources = resources
  }
}

private func invalidateObservedResources(
  _ context: UnsafeMutableRawPointer?, _ identifier: DesktopApplicationsResourceText
) {
  guard let context else { return }
  let observer = Unmanaged<ResourceObservationContext>.fromOpaque(context).takeUnretainedValue()
  let identifier = NativeApplicationRuntime.copyText(identifier)
  MainActor.assumeIsolated { observer.resources?.invalidate(bundleIdentifier: identifier) }
}

@MainActor
struct ApplicationResourcesDependencies {
  var runningDisplayNames: (String) -> [String?]
  var installedApplicationURL: (String) -> URL?
  var displayName: (URL, ApplicationBundlePolicy.InstalledInfo) -> String?
  var icon: (URL) -> NSImage?
  var resourceProbe: (URL, Bool) -> ApplicationBundlePolicy.ResourceProbe?
  var installedInfo: (URL, Bool) -> ApplicationBundlePolicy.InstalledInfo = { _, _ in .init() }

  static func live(workspace: NSWorkspace) -> Self {
    Self(
      runningDisplayNames: {
        NativeApplicationRuntime.names(.bundleDisplayNames, in: workspace, bundleIdentifier: $0)
      },
      installedApplicationURL: {
        NativeApplicationRuntime.installedApplicationURL(in: workspace, bundleIdentifier: $0)
      },
      displayName: { url, info in
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return info.displayName ?? url.deletingPathExtension().lastPathComponent
      },
      icon: { url in
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return workspace.icon(forFile: url.path)
      },
      resourceProbe: ApplicationBundlePolicy.resourceProbe(at:includeIcon:),
      installedInfo: ApplicationBundleDisplayName.installedInfo(at:includeIcon:)
    )
  }

}
