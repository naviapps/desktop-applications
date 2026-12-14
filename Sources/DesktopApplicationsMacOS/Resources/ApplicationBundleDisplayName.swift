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
  static func infoPlistURL(for applicationURL: URL) -> URL {
    let contents = applicationURL.appendingPathComponent("Contents", isDirectory: true)
    // Foundation gives the macOS-specific file precedence in this bundle layout.
    let platformPlist = contents.appendingPathComponent("Info-macos.plist")
    return FileManager.default.fileExists(atPath: platformPlist.path)
      ? platformPlist : contents.appendingPathComponent("Info.plist")
  }

  // Foundation caches Bundle metadata. Read the current installation directly.
  static func installedInfo(at applicationURL: URL) -> [String: String] {
    dictionary(infoPlistURL(for: applicationURL))
  }

  static func dictionary(_ url: URL?) -> [String: String] {
    guard let url, url.isFileURL else { return [:] }
    return url.withUnsafeFileSystemRepresentation { path in
      guard let path else { return [:] }
      let bytes = UnsafeRawBufferPointer(start: path, count: strlen(path))
      return ApplicationBundlePolicy.metadata(atPath: Array(bytes))
    }
  }
}
