import DesktopApplicationsMacOS
import XCTest

@MainActor
final class NamedApplicationQueryTests: XCTestCase {
  func testURLForApplicationNamedPreservesZeroWidthSpace() throws {
    let directory = try temporaryFixtureDirectory()
    let name = "\u{200B}Example"
    let target = try createApplicationBundle(named: name + ".app", in: directory)
    _ = try createApplicationBundle(named: "Example.app", in: directory)
    let result = ApplicationManager().installedApplicationURL(
      named: name, searchDirectories: [directory.path])
    XCTAssertEqual(standardizedPath(result), standardizedPath(target))
  }

  func testURLForApplicationNamedFindsApplicationBundleInSearchDirectory() throws {
    let searchDirectory = try temporaryFixtureDirectory()
    let appURL = try createApplicationBundle(named: "Example.app", in: searchDirectory)
    let resolvedURL = ApplicationManager().installedApplicationURL(
      named: "Example", searchDirectories: [searchDirectory.path])

    XCTAssertEqual(standardizedPath(resolvedURL), standardizedPath(appURL))
  }

  func testURLForApplicationNamedUsesFirstMatchingSearchDirectory() throws {
    let firstSearchDirectory = try temporaryFixtureDirectory()
    let secondSearchDirectory = try temporaryFixtureDirectory()
    let firstAppURL = try createApplicationBundle(named: "Example.app", in: firstSearchDirectory)
    _ = try createApplicationBundle(named: "Example.app", in: secondSearchDirectory)
    let resolvedURL = ApplicationManager().installedApplicationURL(
      named: "Example", searchDirectories: [firstSearchDirectory.path, secondSearchDirectory.path])

    XCTAssertEqual(standardizedPath(resolvedURL), standardizedPath(firstAppURL))
  }

  func testURLForApplicationNamedExpandsTildeSearchDirectory() throws {
    let directoryName = ".desktop-actions-\(UUID().uuidString)"
    let searchDirectory = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(directoryName)
    defer {
      try? FileManager.default.removeItem(at: searchDirectory)
    }
    let appURL = try createApplicationBundle(named: "Example.app", in: searchDirectory)
    let resolvedURL = ApplicationManager().installedApplicationURL(
      named: "Example", searchDirectories: ["~/\(directoryName)"])

    XCTAssertEqual(standardizedPath(resolvedURL), standardizedPath(appURL))
  }

  func testURLForApplicationNamedReturnsNilWhenApplicationBundleIsMissing() throws {
    let searchDirectory = try temporaryFixtureDirectory()
    let resolvedURL = ApplicationManager().installedApplicationURL(
      named: "Missing", searchDirectories: [searchDirectory.path])

    XCTAssertNil(resolvedURL)
  }

  func testURLForApplicationNamedRejectsNonDirectoryApplicationPath() throws {
    let searchDirectory = try temporaryFixtureDirectory()
    let fileURL = searchDirectory.appendingPathComponent("Example.app")
    XCTAssertTrue(FileManager.default.createFile(atPath: fileURL.path, contents: Data()))
    let resolvedURL = ApplicationManager().installedApplicationURL(
      named: "Example", searchDirectories: [searchDirectory.path])

    XCTAssertNil(resolvedURL)
  }

  func testURLForApplicationNamedAcceptsCaseInsensitiveAppSuffix() throws {
    let searchDirectory = try temporaryFixtureDirectory()
    let appURL = try createApplicationBundle(named: "Example.APP", in: searchDirectory)
    let resolvedURL = ApplicationManager().installedApplicationURL(
      named: "Example.APP", searchDirectories: [searchDirectory.path])

    XCTAssertEqual(standardizedPath(resolvedURL), standardizedPath(appURL))
  }

  func testURLForApplicationNamedRejectsPathLikeNames() throws {
    let parentDirectory = try temporaryFixtureDirectory()
    let searchDirectory = parentDirectory.appendingPathComponent("Search")
    let escapedAppURL = parentDirectory.appendingPathComponent("Escaped.app")
    try FileManager.default.createDirectory(at: searchDirectory, withIntermediateDirectories: true)
    try createDirectory(at: escapedAppURL)
    let resolvedURL = ApplicationManager().installedApplicationURL(
      named: "../Escaped", searchDirectories: [searchDirectory.path])

    XCTAssertNil(resolvedURL)
  }

  func testURLForApplicationNamedRejectsTildePrefixedNames() throws {
    let searchDirectory = try temporaryFixtureDirectory()
    _ = try createApplicationBundle(named: "~Example.app", in: searchDirectory)
    let resolvedURL = ApplicationManager().installedApplicationURL(
      named: "~Example", searchDirectories: [searchDirectory.path])

    XCTAssertNil(resolvedURL)
  }

  func testURLForApplicationNamedDoesNotSubstituteTrimmedNames() throws {
    let searchDirectory = try temporaryFixtureDirectory()
    _ = try createApplicationBundle(named: "Example.app", in: searchDirectory)
    let manager = ApplicationManager()

    for name in ["", " Example "] {
      let resolvedURL = manager.installedApplicationURL(
        named: name, searchDirectories: [searchDirectory.path])

      XCTAssertNil(resolvedURL)
    }
  }
}

private func createApplicationBundle(named name: String, in directory: URL) throws -> URL {
  let url = directory.appendingPathComponent(name)
  try createDirectory(at: url)
  return url
}

private func createDirectory(at url: URL) throws {
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

private func standardizedPath(_ url: URL?) -> String? {
  url?.standardized.path
}
