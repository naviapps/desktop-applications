import CDesktopApplications
import Darwin
import Foundation

/// Reads a selected bundle without a running or registered application lookup.
public enum ApplicationBundleDisplayName {
  public struct SelectedInfo: Sendable {
    public let bundleIdentifier: String?
    public let displayName: String
    public let launchTarget: String?
  }

  public static func selectedInfo(at applicationURL: URL) -> SelectedInfo? {
    guard let info = bundleInfo(at: applicationURL, query: .selected),
      let displayName = info.displayName
    else { return nil }
    return SelectedInfo(
      bundleIdentifier: info.bundleIdentifier, displayName: displayName,
      launchTarget: info.launchTarget)
  }

  struct InstalledInfo: Sendable {
    let bundleIdentifier: String?
    let displayName: String?

    init(bundleIdentifier: String? = nil, displayName: String? = nil) {
      self.bundleIdentifier = bundleIdentifier
      self.displayName = displayName
    }
  }

  static func installedInfo(at applicationURL: URL, includeIcon: Bool) -> InstalledInfo {
    let query: Query = includeIcon ? .installedIdentifier : .installedName
    let info = bundleInfo(at: applicationURL, query: query)
    return InstalledInfo(bundleIdentifier: info?.bundleIdentifier, displayName: info?.displayName)
  }

  struct ResourceProbe: Sendable {
    let revision: String
    let bundleIdentifier: String?

    init(revision: String, bundleIdentifier: String? = nil) {
      self.revision = revision
      self.bundleIdentifier = bundleIdentifier
    }
  }

  static func resourceProbe(at url: URL, includeIcon: Bool) -> ResourceProbe? {
    guard url.isFileURL, NativeApplicationRuntime.isCompatible else { return nil }
    return url.withUnsafeFileSystemRepresentation { path in
      guard let path else { return nil }
      let pathBytes = DesktopApplicationsResourceText(
        data: UnsafeRawPointer(path).assumingMemoryBound(to: UInt8.self), length: strlen(path))
      var probe: ResourceProbe?
      withUnsafeMutablePointer(to: &probe) { output in
        desktop_applications_bundle_resource_probe(pathBytes, includeIcon ? 1 : 0, output) {
          context, revision, identifier in
          guard let revision = NativeApplicationRuntime.copyText(revision) else { return }
          context?.assumingMemoryBound(to: ResourceProbe?.self).pointee = ResourceProbe(
            revision: revision, bundleIdentifier: NativeApplicationRuntime.copyText(identifier))
        }
      }
      return probe
    }
  }

  private enum Query: UInt32 {
    case selected = 0
    case installedName = 1
    case installedIdentifier = 2
  }

  private struct BundleInfo {
    let bundleIdentifier: String?
    let displayName: String?
    let launchTarget: String?
  }

  private static func bundleInfo(at url: URL, query: Query) -> BundleInfo? {
    guard NativeApplicationRuntime.isCompatible else { return nil }
    var info: BundleInfo?
    NativeApplicationRuntime.withObject(url as NSURL) { nativeURL in
      withUnsafeMutablePointer(to: &info) { output in
        desktop_applications_macos_visit_bundle_info(nativeURL, query.rawValue, output) {
          context, identifier, name, target in
          context?.assumingMemoryBound(to: BundleInfo?.self).pointee = BundleInfo(
            bundleIdentifier: NativeApplicationRuntime.copyText(identifier),
            displayName: NativeApplicationRuntime.copyText(name),
            launchTarget: NativeApplicationRuntime.copyText(target))
        }
      }
    }
    return info
  }
}
