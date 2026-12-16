import DesktopApplications
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

final class ApplicationBundleDisplayNameTests: XCTestCase {
  func testExplicitCopiesSharingIdentifierKeepTheirOwnNamesAndFallbacks() throws {
    let root = try temporaryFixtureDirectory()
    for (index, info, expected) in [
      (0, ["CFBundleDisplayName": "Chosen Copy", "CFBundleName": "Bundle Name"], "Chosen Copy"),
      (1, ["CFBundleDisplayName": "", "CFBundleName": "Bundle Name"], "Bundle Name"),
      (2, ["CFBundleDisplayName": "", "CFBundleName": ""], "Copy2"),
      (3, ["CFBundleDisplayName": " \n", "CFBundleName": "  Bundle 名  "], "  Bundle 名  "),
      (4, ["CFBundleDisplayName": "\t ", "CFBundleName": "\n "], "Copy4"),
    ] {
      let url = root.appendingPathComponent("Copy\(index).app")
      try writeApplicationFixtureInfo(
        info, bundleIdentifier: "com.example.same",
        to: url.appendingPathComponent("Contents/Info.plist"))
      let bundle = try XCTUnwrap(Bundle(url: url))
      XCTAssertEqual(
        ApplicationBundleDisplayName.displayName(for: bundle, applicationURL: url), expected)
      XCTAssertEqual(
        ApplicationBundleDisplayName.installedInfo(at: url, includeIcon: false).displayName
          ?? url.deletingPathExtension().lastPathComponent,
        expected)
    }
  }
  func testMetadataReaderIgnoresOversizedPropertyLists() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let contents = url.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let info: [String: Any] = [
      "CFBundleDisplayName": "Oversized", "CFBundleIdentifier": "com.example.large",
      "padding": Data(count: 4 * 1024 * 1024),
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    let result = ApplicationBundlePolicy.installedInfo(at: url, localizedInfoURL: nil)
    XCTAssertNil(result.bundleIdentifier)
    XCTAssertNil(result.displayName)
  }

  func testFreshDisplayNameReadsOpenStepLocalizedStrings() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let bundle = try makeLocalizedBundle(
      at: url, identifier: "com.example.openstep", localizedDisplayName: "Original")
    let strings = try XCTUnwrap(bundle.url(forResource: "InfoPlist", withExtension: "strings"))
    try Data(#""CFBundleDisplayName" = "Updated Name";"#.utf8).write(to: strings)

    XCTAssertEqual(
      ApplicationBundleDisplayName.installedInfo(at: url, includeIcon: false).displayName,
      "Updated Name")
  }

  @MainActor
  func testLocalizedSelectedCopyIsIndependentOfCompetingRunningMetadata() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let identifier = "com.example.same"
    let bundle = try makeLocalizedBundle(
      at: url, identifier: identifier, localizedDisplayName: "Selected Localized Copy")
    let resources = ApplicationResources(
      dependencies: ApplicationResourcesDependencies(
        runningDisplayNames: { _ in ["Running Copy"] }, installedApplicationURL: { _ in url },
        displayName: { _, _ in "Registered Copy" }, icon: { _ in nil },
        resourceProbe: { _, _ in nil }))
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier), "Running Copy")
    XCTAssertEqual(
      ApplicationBundleDisplayName.displayName(for: bundle, applicationURL: url),
      "Selected Localized Copy")
    XCTAssertEqual(
      ApplicationBundleDisplayName.installedInfo(at: url, includeIcon: false).displayName,
      "Selected Localized Copy")
  }

  func testBlankLocalizedDisplayNameFallsBackToUnlocalizedDisplayName() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let bundle = try makeLocalizedBundle(
      at: url, identifier: "com.example.blank-localized", localizedDisplayName: " \n\t")
    XCTAssertEqual(
      bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String, " \n\t")
    XCTAssertEqual(
      ApplicationBundleDisplayName.displayName(for: bundle, applicationURL: url),
      "Unlocalized Copy")
    XCTAssertEqual(
      ApplicationBundleDisplayName.installedInfo(at: url, includeIcon: false).displayName,
      "Unlocalized Copy")
  }

  func testInstalledNameUsesEachKeyInOrderAndIdentifierOnlyFromBasePlist() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let identifier = "com.example.localized"
    let bundle = try makeLocalizedBundle(
      at: url, identifier: identifier, localizedDisplayName: "Original")
    let strings = try XCTUnwrap(bundle.url(forResource: "InfoPlist", withExtension: "strings"))
    let localized: [String: Any] = [
      "CFBundleDisplayName": 1, "CFBundleName": "  Localized Bundle Name  ",
      "CFBundleIdentifier": "com.example.other",
    ]
    try PropertyListSerialization.data(fromPropertyList: localized, format: .xml, options: 0)
      .write(to: strings)

    let first = ApplicationBundleDisplayName.installedInfo(at: url, includeIcon: false)
    XCTAssertEqual(first.bundleIdentifier, identifier)
    XCTAssertEqual(first.displayName, "Unlocalized Copy")

    try writeApplicationFixtureInfo(
      ["CFBundleDevelopmentRegion": "en", "CFBundleName": "Secondary Name"],
      bundleIdentifier: " \(identifier)\n", to: url.appendingPathComponent("Contents/Info.plist"))
    let updated = ApplicationBundleDisplayName.installedInfo(at: url, includeIcon: false)
    XCTAssertEqual(updated.bundleIdentifier, identifier)
    XCTAssertEqual(updated.displayName, "  Localized Bundle Name  ")
  }

  private func makeLocalizedBundle(
    at url: URL, identifier: String, localizedDisplayName: String
  ) throws -> Bundle {
    let localization = url.appendingPathComponent("Contents/Resources/en.lproj")
    try FileManager.default.createDirectory(at: localization, withIntermediateDirectories: true)
    let info = [
      "CFBundleDevelopmentRegion": "en", "CFBundleDisplayName": "Unlocalized Copy",
      "CFBundleName": "Secondary Name",
    ]
    try writeApplicationFixtureInfo(
      info, bundleIdentifier: identifier, to: url.appendingPathComponent("Contents/Info.plist"))
    let localized = ["CFBundleDisplayName": localizedDisplayName]
    try PropertyListSerialization.data(fromPropertyList: localized, format: .xml, options: 0)
      .write(to: localization.appendingPathComponent("InfoPlist.strings"))
    return try XCTUnwrap(Bundle(url: url))
  }

}
