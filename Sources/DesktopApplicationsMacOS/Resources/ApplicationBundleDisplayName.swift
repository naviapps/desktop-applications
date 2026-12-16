import CDesktopApplications
import Foundation

/// Reads a selected bundle without a running or registered application lookup.
public enum ApplicationBundleDisplayName {
  public struct SelectedInfo: Sendable {
    public let bundleIdentifier: String?
    public let displayName: String
    public let launchTarget: String?
  }

  public static func selectedInfo(at applicationURL: URL) -> SelectedInfo? {
    guard NativeApplicationRuntime.isCompatible else { return nil }
    var info: SelectedInfo?
    NativeApplicationRuntime.withObject(applicationURL as NSURL) { nativeURL in
      withUnsafeMutablePointer(to: &info) { output in
        desktop_applications_macos_visit_bundle_info(nativeURL, 0, output) {
          context, identifier, name, target in
          guard let context, let name = NativeApplicationRuntime.copyText(name) else { return }
          context.assumingMemoryBound(to: SelectedInfo?.self).pointee = SelectedInfo(
            bundleIdentifier: NativeApplicationRuntime.copyText(identifier), displayName: name,
            launchTarget: NativeApplicationRuntime.copyText(target))
        }
      }
    }
    return info
  }
}
