import DesktopApplicationsMacOS
import Foundation
import XCTest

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
      let selected = try XCTUnwrap(ApplicationBundleDisplayName.selectedInfo(at: url))
      XCTAssertEqual(selected.bundleIdentifier, "com.example.same")
      XCTAssertEqual(selected.displayName, expected)
    }
  }

  func testBundleLookupRejectsNonFileAndUnavailableSelectedURLs() throws {
    let remote = try XCTUnwrap(URL(string: "https://example.invalid/Selected.app"))
    let root = try temporaryFixtureDirectory()
    let missing = root.appendingPathComponent("Missing.app")
    let file = root.appendingPathComponent("Plain File.app")
    try Data().write(to: file)

    for url in [remote, missing, file] {
      XCTAssertNil(ApplicationBundleDisplayName.selectedInfo(at: url))
    }
  }

  @MainActor
  func testInstalledMetadataReaderIgnoresOversizedPropertyLists() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let contents = url.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let registeredIdentifier = "com.example.resources.fixture.\(UUID().uuidString)"
    let plistIdentifier = "com.example.large"
    let info: [String: Any] = [
      "CFBundleDisplayName": "Oversized", "CFBundleIdentifier": plistIdentifier,
      "padding": Data(count: 4 * 1024 * 1024),
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    let workspace = RegistrationWorkspace(bundleIdentifier: registeredIdentifier, preferred: url)
    let resources = ApplicationResources(workspace: workspace)
    XCTAssertEqual(
      resources.displayName(forBundleIdentifier: registeredIdentifier),
      url.deletingPathExtension().lastPathComponent)

    let selected = try XCTUnwrap(ApplicationBundleDisplayName.selectedInfo(at: url))
    XCTAssertEqual(selected.bundleIdentifier, plistIdentifier)
    XCTAssertEqual(selected.displayName, "Oversized")
  }

  func testFreshDisplayNameReadsOpenStepLocalizedStrings() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let bundle = try makeLocalizedBundle(
      at: url, identifier: "com.example.openstep", localizedDisplayName: "Original")
    let strings = try XCTUnwrap(bundle.url(forResource: "InfoPlist", withExtension: "strings"))
    try Data(#""CFBundleDisplayName" = "Updated Name";"#.utf8).write(to: strings)

    XCTAssertEqual(ApplicationBundleDisplayName.selectedInfo(at: url)?.displayName, "Updated Name")
  }

  @MainActor
  func testLocalizedSelectedCopyIsIndependentOfRegisteredCopy() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let registered = try temporaryFixtureDirectory(pathExtension: "app")
    let identifier = "com.example.resources.fixture.\(UUID().uuidString)"
    _ = try makeLocalizedBundle(
      at: url, identifier: identifier, localizedDisplayName: "Selected Localized Copy")
    try writeApplicationFixtureInfo(
      ["CFBundleDisplayName": "Registered Copy"], bundleIdentifier: identifier,
      to: registered.appendingPathComponent("Contents/Info.plist"))
    let workspace = RegistrationWorkspace(bundleIdentifier: identifier, preferred: registered)
    let resources = ApplicationResources(workspace: workspace)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier), "Registered Copy")
    XCTAssertEqual(
      ApplicationBundleDisplayName.selectedInfo(at: url)?.displayName,
      "Selected Localized Copy")
  }

  func testBlankLocalizedDisplayNameFallsBackToUnlocalizedDisplayName() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let bundle = try makeLocalizedBundle(
      at: url, identifier: "com.example.blank-localized", localizedDisplayName: " \n\t")
    XCTAssertEqual(
      bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String, " \n\t")
    XCTAssertEqual(
      ApplicationBundleDisplayName.selectedInfo(at: url)?.displayName,
      "Unlocalized Copy")
  }

  @MainActor
  func testInstalledNameUsesEachKeyInOrderAndIdentifierOnlyFromBasePlist() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let identifier = "com.example.resources.fixture.\(UUID().uuidString)"
    let bundle = try makeLocalizedBundle(
      at: url, identifier: identifier, localizedDisplayName: "Original")
    let strings = try XCTUnwrap(bundle.url(forResource: "InfoPlist", withExtension: "strings"))
    let localized: [String: Any] = [
      "CFBundleDisplayName": 1, "CFBundleName": "  Localized Bundle Name  ",
      "CFBundleIdentifier": "com.example.other",
    ]
    try PropertyListSerialization.data(fromPropertyList: localized, format: .xml, options: 0)
      .write(to: strings)

    let workspace = RegistrationWorkspace(bundleIdentifier: identifier, preferred: url)
    let resources = ApplicationResources(workspace: workspace)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier), "Unlocalized Copy")
    XCTAssertEqual(
      ApplicationBundleDisplayName.selectedInfo(at: url)?.displayName, "Unlocalized Copy")

    try writeApplicationFixtureInfo(
      ["CFBundleDevelopmentRegion": "en", "CFBundleName": "Secondary Name"],
      bundleIdentifier: " \(identifier)\n", to: url.appendingPathComponent("Contents/Info.plist"))
    XCTAssertEqual(
      resources.displayName(forBundleIdentifier: identifier), "  Localized Bundle Name  ")
    let selected = try XCTUnwrap(ApplicationBundleDisplayName.selectedInfo(at: url))
    XCTAssertEqual(selected.bundleIdentifier, " \(identifier)\n")
    XCTAssertEqual(selected.displayName, "  Localized Bundle Name  ")
    XCTAssertNil(selected.launchTarget)
  }

  func testSelectedLaunchTargetPreservesRawSpellingAndFoundationAdmission() throws {
    let root = try temporaryFixtureDirectory()
    for identifier in [
      "Team.Éxample", "undotted", "internal~.tilde", "good\\id.example",
      "", " leading.id", ".bad\u{200B}id", "bad\u{FEFF}.id", "bad\u{0085}.id",
      "~bad.id", "bad/id",
    ] {
      let url = root.appendingPathComponent(UUID().uuidString).appendingPathExtension("APP")
      try writeApplicationFixtureInfo(
        [:], bundleIdentifier: identifier,
        to: url.appendingPathComponent("Contents/Info.plist"))
      let selected = try XCTUnwrap(ApplicationBundleDisplayName.selectedInfo(at: url))
      XCTAssertEqual(selected.bundleIdentifier, identifier)
      switch identifier {
      case "Team.Éxample", "internal~.tilde", "good\\id.example":
        XCTAssertEqual(selected.launchTarget, identifier)
      case "undotted":
        XCTAssertEqual(selected.launchTarget, url.path)
      default:
        XCTAssertNil(selected.launchTarget)
      }
    }
  }

  func testSelectedMetadataSupportsBundlesWithoutContentsLayout() throws {
    let root = try temporaryFixtureDirectory()
    let flat = root.appendingPathComponent("Selected.app")
    let other = root.appendingPathComponent("Selected.bundle")
    for url in [flat, other] {
      try writeApplicationFixtureInfo(
        ["CFBundleName": "Selected"], bundleIdentifier: "flat",
        to: url.appendingPathComponent("Info.plist"))
      let selected = try XCTUnwrap(ApplicationBundleDisplayName.selectedInfo(at: url))
      XCTAssertEqual(selected.bundleIdentifier, "flat")
      XCTAssertEqual(selected.displayName, "Selected")
      XCTAssertEqual(selected.launchTarget, url == flat ? url.path : nil)
    }
    let link = root.appendingPathComponent("Selected # %2F Cafe\u{301}.APP")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: flat)
    let linked = try XCTUnwrap(ApplicationBundleDisplayName.selectedInfo(at: link))
    XCTAssertEqual(linked.bundleIdentifier, "flat")
    XCTAssertEqual(linked.displayName, "Selected")
    XCTAssertEqual(Array(try XCTUnwrap(linked.launchTarget).utf8), Array(link.path.utf8))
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
