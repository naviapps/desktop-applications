import Darwin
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
    guard let path = filePath(applicationURL) else { return [:] }
    return ApplicationBundlePolicy.metadata(atPath: path, installed: true)
  }

  static func dictionary(_ url: URL?) -> [String: String] {
    guard let url, let path = filePath(url) else { return [:] }
    return ApplicationBundlePolicy.metadata(atPath: path, installed: false)
  }

  static func resourceProbe(at url: URL, includeIcon: Bool) -> ApplicationBundlePolicy
    .ResourceProbe?
  {
    guard let path = filePath(url) else { return nil }
    return ApplicationBundlePolicy.resourceProbe(atPath: path, includeIcon: includeIcon)
  }

  private static func filePath(_ url: URL) -> [UInt8]? {
    guard url.isFileURL else { return nil }
    return url.withUnsafeFileSystemRepresentation { path in
      guard let path else { return nil }
      return Array(UnsafeRawBufferPointer(start: path, count: strlen(path)))
    }
  }
}
