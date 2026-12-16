import DesktopApplications
import Foundation

/// Reads the explicitly supplied bundle, without resolving another installed or running copy.
public enum ApplicationBundleDisplayName {
  public static func displayName(for bundle: Bundle, applicationURL: URL) -> String {
    let candidates = ["CFBundleDisplayName", "CFBundleName"].flatMap { key in
      [bundle.object(forInfoDictionaryKey: key) as? String, bundle.infoDictionary?[key] as? String]
    }
    return ApplicationBundlePolicy.displayName(from: candidates)
      ?? applicationURL.deletingPathExtension().lastPathComponent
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
