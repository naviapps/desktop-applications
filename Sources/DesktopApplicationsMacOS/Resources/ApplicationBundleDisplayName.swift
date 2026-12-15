import DesktopApplications
import Foundation

/// Reads the explicitly supplied bundle, without resolving another installed or running copy.
public enum ApplicationBundleDisplayName {
  public static func displayName(for bundle: Bundle, applicationURL: URL) -> String {
    resolve(
      applicationURL: applicationURL,
      localized: { bundle.object(forInfoDictionaryKey: $0) as? String },
      unlocalized: { bundle.infoDictionary?[$0] as? String })
  }

  static func freshDisplayName(
    for bundle: Bundle, applicationURL: URL, info: [String: String]
  ) -> String {
    let localized = ApplicationBundleMetadata.dictionary(
      bundle.url(forResource: "InfoPlist", withExtension: "strings"))
    return resolve(
      applicationURL: applicationURL, localized: { localized[$0] },
      unlocalized: { info[$0] })
  }

  private static func resolve(
    applicationURL: URL, localized: (String) -> String?, unlocalized: (String) -> String?
  ) -> String {
    let candidates = ["CFBundleDisplayName", "CFBundleName"].flatMap { key in
      [localized(key), unlocalized(key)]
    }
    return ApplicationBundlePolicy.displayName(from: candidates)
      ?? applicationURL.deletingPathExtension().lastPathComponent
  }
}

enum ApplicationBundleMetadata {
  // Foundation caches Bundle metadata. Read the current installation directly.
  static func installedInfo(at applicationURL: URL) -> [String: String] {
    ApplicationBundlePolicy.metadata(at: applicationURL, installed: true)
  }

  static func dictionary(_ url: URL?) -> [String: String] {
    guard let url else { return [:] }
    return ApplicationBundlePolicy.metadata(at: url, installed: false)
  }

  static func resourceProbe(at url: URL, includeIcon: Bool) -> ApplicationBundlePolicy
    .ResourceProbe?
  {
    ApplicationBundlePolicy.resourceProbe(at: url, includeIcon: includeIcon)
  }
}
