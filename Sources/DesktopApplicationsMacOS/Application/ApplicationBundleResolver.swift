import DesktopApplications
import Foundation

struct ApplicationBundleResolver: Sendable {
  private let searchDirectories: [String]

  init(searchDirectories: [String]) {
    self.searchDirectories = searchDirectories
  }

  func urlForApplication(
    named name: String, pathIsDirectory: (URL) -> Bool? = Self.pathIsDirectory
  ) -> URL? {
    guard let fileName = ApplicationBundlePolicy.launchPlan(for: name)?.bundleFileName else {
      return nil
    }
    return urlForApplication(bundleFileName: fileName, pathIsDirectory: pathIsDirectory)
  }

  func urlForApplication(bundleFileName: String, pathIsDirectory: (URL) -> Bool?) -> URL? {
    // Foundation's native URL conversion can discard a trailing NUL.
    for directory in searchDirectories where !directory.utf8.contains(0) {
      let expanded = (directory as NSString).expandingTildeInPath
      let url = URL(fileURLWithPath: expanded, isDirectory: true)
        .appendingPathComponent(bundleFileName, isDirectory: true)
      if pathIsDirectory(url) == true {
        return url
      }
    }
    return nil
  }

  static func hasApplicationExtension(_ url: URL) -> Bool {
    url.pathExtension.lowercased() == "app"
  }

  static func pathIsDirectory(_ url: URL) -> Bool? {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
      return nil
    }
    return isDirectory.boolValue
  }
}
