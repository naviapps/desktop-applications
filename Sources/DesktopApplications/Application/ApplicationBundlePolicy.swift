import CDesktopApplications
import Darwin
import Foundation

package enum ApplicationBundlePolicy {
  package static func displayName(from candidates: [String?]) -> String? {
    guard NativeCore.isCompatible else { return nil }
    for case let candidate? in candidates {
      if withNativeText(candidate, desktop_applications_bundle_name_is_usable) == 1 {
        return candidate
      }
    }
    return nil
  }

  package struct InstalledInfo: Sendable {
    package let bundleIdentifier: String?
    package let displayName: String?

    package init(bundleIdentifier: String? = nil, displayName: String? = nil) {
      self.bundleIdentifier = bundleIdentifier
      self.displayName = displayName
    }
  }

  package static func installedInfo(at url: URL, localizedInfoURL: URL?) -> InstalledInfo {
    withBundlePath(url) { path in
      func read(_ localization: DesktopApplicationsResourceText) -> InstalledInfo {
        var info = InstalledInfo()
        withUnsafeMutablePointer(to: &info) { output in
          desktop_applications_bundle_installed_name(path, localization, output) {
            context, identifier, name in
            context?.assumingMemoryBound(to: InstalledInfo.self).pointee = InstalledInfo(
              bundleIdentifier: ApplicationBundlePolicy.copyText(identifier),
              displayName: ApplicationBundlePolicy.copyText(name))
          }
        }
        return info
      }
      if let localizedInfoURL, let info = withBundlePath(localizedInfoURL, read) {
        return info
      }
      return read(DesktopApplicationsResourceText(data: nil, length: 0))
    } ?? InstalledInfo()
  }

  package struct ResourceProbe: Sendable {
    package let revision: String
    package let bundleIdentifier: String?

    package init(revision: String, bundleIdentifier: String? = nil) {
      self.revision = revision
      self.bundleIdentifier = bundleIdentifier
    }
  }

  package static func resourceProbe(at url: URL, includeIcon: Bool) -> ResourceProbe? {
    withBundlePath(url) { path -> ResourceProbe? in
      var probe: ResourceProbe?
      withUnsafeMutablePointer(to: &probe) { output in
        desktop_applications_bundle_resource_probe(path, includeIcon ? 1 : 0, output) {
          context, revision, identifier in
          if let revision = ApplicationBundlePolicy.copyText(revision) {
            context?.assumingMemoryBound(to: ResourceProbe?.self).pointee = ResourceProbe(
              revision: revision,
              bundleIdentifier: ApplicationBundlePolicy.copyText(identifier))
          }
        }
      }
      return probe
    } ?? nil
  }

  private static func withBundlePath<Value>(
    _ url: URL, _ body: (DesktopApplicationsResourceText) -> Value
  ) -> Value? {
    guard url.isFileURL, NativeCore.isCompatible else { return nil }
    return url.withUnsafeFileSystemRepresentation { path in
      guard let path else { return nil }
      return body(
        DesktopApplicationsResourceText(
          data: UnsafeRawPointer(path).assumingMemoryBound(to: UInt8.self), length: strlen(path)))
    }
  }

  private static func copyText(_ text: DesktopApplicationsResourceText) -> String? {
    guard let data = text.data else { return nil }
    return String(decoding: UnsafeBufferPointer(start: data, count: text.length), as: UTF8.self)
  }
}
