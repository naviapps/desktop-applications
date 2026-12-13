import Foundation

struct ApplicationBundleResolver: Sendable {
  private let searchDirectories: [String]

  init(searchDirectories: [String]) {
    self.searchDirectories = searchDirectories
  }

  func urlForApplication(
    named name: String, pathIsDirectory: (URL) -> Bool? = Self.pathIsDirectory
  ) -> URL? {
    guard isPlainApplicationName(name) else { return nil }

    let fileName = applicationBundleFileName(for: name)
    // Foundation's native URL conversion can discard a trailing NUL.
    for directory in searchDirectories where !directory.utf8.contains(0) {
      let expanded = (directory as NSString).expandingTildeInPath
      let url = URL(fileURLWithPath: expanded, isDirectory: true)
        .appendingPathComponent(fileName, isDirectory: true)
      if pathIsDirectory(url) == true {
        return url
      }
    }
    return nil
  }

  private func isPlainApplicationName(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix("~") && !name.contains("/") && !name.utf8.contains(0)
  }

  private func applicationBundleFileName(for name: String) -> String {
    let url = URL(fileURLWithPath: name, isDirectory: false)
    guard !Self.hasApplicationExtension(url) else {
      return name
    }
    return "\(name).app"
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
