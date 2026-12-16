import CDesktopApplications
import DesktopApplications
import Foundation

/// Reads a selected bundle without a running or registered application lookup.
public enum ApplicationBundleDisplayName {
  public struct SelectedInfo: Sendable {
    public let bundleIdentifier: String?
    public let displayName: String
    public let launchTarget: String?
  }

  public static func selectedInfo(at applicationURL: URL) -> SelectedInfo? {
    guard applicationURL.isFileURL, let bundle = Bundle(url: applicationURL) else { return nil }
    let metadata = ApplicationBundlePolicy.selectedBundleMetadata(
      at: applicationURL,
      localizedInfoURL: bundle.url(forResource: "InfoPlist", withExtension: "strings"))
    let launchTarget: String?
    if applicationURL.pathExtension.lowercased() == "app" {
      launchTarget =
        switch metadata?.launchTarget {
        case DesktopApplicationsBundleSelectedLaunchTarget_Identifier: metadata?.bundleIdentifier
        case DesktopApplicationsBundleSelectedLaunchTarget_SelectedPath: applicationURL.path
        default: nil
        }
    } else {
      launchTarget = nil
    }
    return SelectedInfo(
      bundleIdentifier: metadata?.bundleIdentifier,
      displayName: metadata?.displayName
        ?? applicationURL.deletingPathExtension().lastPathComponent,
      launchTarget: launchTarget)
  }

  static func installedInfo(
    at applicationURL: URL, includeIcon: Bool
  ) -> ApplicationBundlePolicy.InstalledInfo {
    // Foundation chooses the localized resource. Rust reads the current metadata bytes.
    let bundle = !includeIcon && applicationURL.isFileURL ? Bundle(url: applicationURL) : nil
    let info = ApplicationBundlePolicy.installedInfo(
      at: applicationURL,
      localizedInfoURL: bundle?.url(forResource: "InfoPlist", withExtension: "strings"))
    return bundle == nil ? .init(bundleIdentifier: info.bundleIdentifier) : info
  }
}
