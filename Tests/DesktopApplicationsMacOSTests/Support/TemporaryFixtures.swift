import Foundation
import XCTest

enum TemporaryExecutableKind {
  case executableFile
  case nonExecutableFile
  case directory
  case missing
}

func writeApplicationFixtureInfo(
  _ fields: [String: String], bundleIdentifier: String, to plist: URL,
  options: Data.WritingOptions = []
) throws {
  try FileManager.default.createDirectory(
    at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
  var info = fields
  info["CFBundleIdentifier"] = bundleIdentifier
  info["CFBundlePackageType"] = "APPL"
  try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    .write(to: plist, options: options)
}

extension XCTestCase {
  func temporaryFixtureDirectory(pathExtension: String? = nil) throws -> URL {
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("example-\(UUID().uuidString)")
    let url = pathExtension.map { path.appendingPathExtension($0) } ?? path
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    addTeardownBlock {
      try FileManager.default.removeItem(at: url)
    }
    return url
  }

  func temporaryFileURL(pathExtension: String = "txt") throws -> URL {
    let url = try temporaryFixtureDirectory()
      .appendingPathComponent("example").appendingPathExtension(pathExtension)
    try Data().write(to: url)
    return url
  }

  func temporaryApplicationBundleURL(
    packageType: String = "APPL",
    executableKind: TemporaryExecutableKind = .executableFile,
    bundleIdentifier: String? = "com.example.app",
    macOSBundleIdentifier: String? = nil
  ) throws -> URL {
    let applicationDirectory = try temporaryFixtureDirectory(pathExtension: "app")
    let contentsDirectory = applicationDirectory.appendingPathComponent("Contents")
    let executableDirectory = contentsDirectory.appendingPathComponent("MacOS")
    let executableURL = executableDirectory.appendingPathComponent("Example")
    try FileManager.default.createDirectory(
      at: executableDirectory,
      withIntermediateDirectories: true
    )
    var properties = ["CFBundleExecutable": "Example", "CFBundlePackageType": packageType]
    properties["CFBundleIdentifier"] = bundleIdentifier
    let infoPlist = try PropertyListSerialization.data(
      fromPropertyList: properties, format: .xml, options: 0)
    try infoPlist.write(to: contentsDirectory.appendingPathComponent("Info.plist"))
    if let macOSBundleIdentifier {
      properties["CFBundleIdentifier"] = macOSBundleIdentifier
      let platformPlist = try PropertyListSerialization.data(
        fromPropertyList: properties, format: .xml, options: 0)
      try platformPlist.write(to: contentsDirectory.appendingPathComponent("Info-macos.plist"))
    }
    switch executableKind {
    case .executableFile, .nonExecutableFile:
      try Data().write(to: executableURL)
      try FileManager.default.setAttributes(
        [.posixPermissions: executableKind == .executableFile ? 0o755 : 0o644],
        ofItemAtPath: executableURL.path
      )
    case .directory:
      try FileManager.default.createDirectory(
        at: executableURL,
        withIntermediateDirectories: false
      )
    case .missing:
      break
    }
    return applicationDirectory
  }
}
