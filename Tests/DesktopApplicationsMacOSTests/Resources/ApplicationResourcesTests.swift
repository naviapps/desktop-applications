import AppKit
import DesktopApplications
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationResourcesTests: XCTestCase {
  func testInvalidIdentifierDoesNotClearUnrelatedResources() {
    let first = "com.example.first"
    let second = "com.example.second"
    var loads = 0
    let resources = ApplicationResources(
      dependencies: ApplicationResourcesDependencies(
        runningDisplayNames: { _ in [] },
        installedApplicationURL: { URL(fileURLWithPath: "/\($0).app") },
        displayName: { _, _ in
          loads += 1
          return "Revision \(loads)"
        },
        icon: { _ in nil },
        resourceProbe: { _, _ in .init(revision: "1") }))
    XCTAssertEqual(resources.displayName(forBundleIdentifier: first), "Revision 1")
    XCTAssertEqual(resources.displayName(forBundleIdentifier: second), "Revision 2")

    for malformed in [" \n", "com.example\0.app"] {
      resources.invalidate(bundleIdentifier: malformed)
      XCTAssertEqual(resources.displayName(forBundleIdentifier: first), "Revision 1")
      XCTAssertEqual(resources.displayName(forBundleIdentifier: second), "Revision 2")
    }

    resources.invalidate(bundleIdentifier: " \(first)\n")
    XCTAssertEqual(resources.displayName(forBundleIdentifier: first), "Revision 3")
    XCTAssertEqual(resources.displayName(forBundleIdentifier: second), "Revision 2")
    resources.invalidate()
    XCTAssertEqual(resources.displayName(forBundleIdentifier: first), "Revision 4")
    XCTAssertEqual(resources.displayName(forBundleIdentifier: second), "Revision 5")
  }

  func testCopiesRevisionsMissingInstallationsAndInvalidationReloadNativeIcons() throws {
    let first = URL(fileURLWithPath: "/selected.app")
    var installed: URL? = first
    var revision = "1"
    var loads = 0
    let image = NSImage(size: NSSize(width: 16, height: 16))
    let resources = ApplicationResources(
      dependencies: ApplicationResourcesDependencies(
        runningDisplayNames: { _ in [] }, installedApplicationURL: { _ in installed },
        displayName: { _, _ in nil },
        icon: { _ in
          loads += 1
          return image
        },
        resourceProbe: { _, _ in .init(revision: revision) }))
    XCTAssertTrue(resources.icon(forBundleIdentifier: "com.example.app") === image)
    XCTAssertTrue(resources.icon(forBundleIdentifier: "com.example.app") === image)
    XCTAssertEqual(loads, 1)
    installed = URL(fileURLWithPath: "/another.app")
    XCTAssertNotNil(resources.icon(forBundleIdentifier: "com.example.app"))
    revision = "2"
    XCTAssertNotNil(resources.icon(forBundleIdentifier: "com.example.app"))
    resources.invalidate(bundleIdentifier: "com.example.app")
    XCTAssertNotNil(resources.icon(forBundleIdentifier: "com.example.app"))
    installed = nil
    XCTAssertNil(resources.icon(forBundleIdentifier: "com.example.app"))
    installed = first
    XCTAssertNotNil(resources.icon(forBundleIdentifier: "com.example.app"))
    XCTAssertEqual(loads, 5)
    resources.invalidate()
    XCTAssertNotNil(resources.icon(forBundleIdentifier: "com.example.app"))
    XCTAssertEqual(loads, 6)
  }

  func testRunningDisplayNameIsFreshAndDoesNotReplaceExplicitBundleName() throws {
    let canonical = "com.example.app"
    let firstName = "  Running Copy  \n"
    var running: [String?] = [nil, "\u{200B}", firstName, "Another Running Copy"]
    var installed: URL? = URL(fileURLWithPath: "/registered.app")
    var installationLookups = 0
    let resources = ApplicationResources(
      dependencies: ApplicationResourcesDependencies(
        runningDisplayNames: {
          XCTAssertEqual($0, canonical)
          return running
        },
        installedApplicationURL: {
          XCTAssertEqual($0, canonical)
          installationLookups += 1
          return installed
        },
        displayName: { _, _ in "Registered Copy" }, icon: { _ in nil },
        resourceProbe: { _, _ in .init(revision: "1") }))
    XCTAssertEqual(resources.displayName(forBundleIdentifier: " \(canonical)\n"), firstName)
    running = ["Renamed Running Copy"]
    XCTAssertEqual(resources.displayName(forBundleIdentifier: canonical), "Renamed Running Copy")
    XCTAssertEqual(installationLookups, 0)
    running = [" \n\u{200B}"]
    XCTAssertEqual(resources.displayName(forBundleIdentifier: " \(canonical)\n"), "Registered Copy")
    running = []
    XCTAssertEqual(resources.displayName(forBundleIdentifier: "com.example.app"), "Registered Copy")
    installed = nil
    XCTAssertNil(resources.displayName(forBundleIdentifier: "com.example.app"))
    XCTAssertNil(resources.displayName(forBundleIdentifier: " \n"))
  }

  func testMissingNativeIconIsRetriedWithoutCachingFallback() {
    var loads = 0
    let resources = ApplicationResources(
      dependencies: ApplicationResourcesDependencies(
        runningDisplayNames: { _ in [] },
        installedApplicationURL: { _ in URL(fileURLWithPath: "/selected.app") },
        displayName: { _, _ in nil },
        icon: { _ in
          loads += 1
          return loads == 1 ? nil : NSImage(size: NSSize(width: 16, height: 16))
        },
        resourceProbe: { _, _ in .init(revision: "1") }))
    XCTAssertNil(resources.icon(forBundleIdentifier: "com.example.app"))
    XCTAssertNotNil(resources.icon(forBundleIdentifier: "com.example.app"))
    XCTAssertEqual(loads, 2)
  }

  func testRemovedInstallationReturnsNoResourcesAndReinstallationIsReadFresh() throws {
    let root = try temporaryFixtureDirectory()
    let application = root.appendingPathComponent("Fixture.app")
    let identifier = "com.example.resources.fixture.\(UUID().uuidString)"
    func install(_ name: String) throws {
      try writeApplicationFixtureInfo(
        ["CFBundleDisplayName": name], bundleIdentifier: identifier,
        to: application.appendingPathComponent("Contents/Info.plist"))
    }
    try install("Installed Copy")
    // Keep a stale registry location after removal without registering a fixture app.
    let workspace = RegistrationWorkspace(bundleIdentifier: identifier, preferred: application)
    let resources = ApplicationResources(workspace: workspace)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier), "Installed Copy")
    XCTAssertNotNil(resources.icon(forBundleIdentifier: identifier))

    try FileManager.default.removeItem(at: application)
    XCTAssertNil(resources.displayName(forBundleIdentifier: identifier))
    XCTAssertNil(resources.icon(forBundleIdentifier: identifier))

    try install("Reinstalled Copy")
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier), "Reinstalled Copy")
    XCTAssertNotNil(resources.icon(forBundleIdentifier: identifier))
    XCTAssertEqual(workspace.lookedUpBundleIdentifiers, Array(repeating: identifier, count: 6))
  }

  func testInstalledResourcesRejectReplacedBundleAndRecoverOriginalIdentifier() throws {
    let root = try temporaryFixtureDirectory()
    let application = root.appendingPathComponent("Selected.app")
    let plist = application.appendingPathComponent("Contents/Info.plist")
    let original = "com.example.resources.a"
    func install(_ identifier: String, name: String, time: TimeInterval) throws {
      try writeApplicationFixtureInfo(
        ["CFBundleDisplayName": name], bundleIdentifier: identifier, to: plist, options: .atomic)
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: plist.path)
    }

    let originalIcon = NSImage(size: NSSize(width: 16, height: 16))
    let replacementIcon = NSImage(size: NSSize(width: 32, height: 32))
    let restoredIcon = NSImage(size: NSSize(width: 64, height: 64))
    var icon = originalIcon
    var runningName: String?
    var dependencies = ApplicationResourcesDependencies.live(workspace: .shared)
    // Keep Launch Services' stale result without registering or launching these fixtures.
    dependencies.installedApplicationURL = { _ in application }
    dependencies.runningDisplayNames = { _ in [runningName] }
    dependencies.icon = { _ in icon }
    let loadInfo = dependencies.installedInfo
    var nameMetadataLoads = 0
    dependencies.installedInfo = { url, includeIcon in
      nameMetadataLoads += 1
      return loadInfo(url, includeIcon)
    }
    let resources = ApplicationResources(dependencies: dependencies)

    try install("\u{2003}\(original)\u{3000}", name: "Original App", time: 1_000)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: original), "Original App")
    XCTAssertTrue(resources.icon(forBundleIdentifier: original) === originalIcon)
    XCTAssertEqual(nameMetadataLoads, 1)

    try install("com.example.resources.b", name: "Replacement App", time: 2_000)
    icon = replacementIcon
    XCTAssertNil(
      resources.displayName(forBundleIdentifier: original),
      "A stale registration must not display the replacement application's name.")
    XCTAssertNil(
      resources.icon(forBundleIdentifier: original),
      "A stale registration must not display the replacement application's icon.")
    XCTAssertEqual(nameMetadataLoads, 2)
    runningName = "Running Original"
    XCTAssertEqual(resources.displayName(forBundleIdentifier: original), runningName)
    runningName = nil

    try install(original, name: "Restored App", time: 3_000)
    icon = restoredIcon
    XCTAssertEqual(resources.displayName(forBundleIdentifier: original), "Restored App")
    XCTAssertTrue(resources.icon(forBundleIdentifier: original) === restoredIcon)
    XCTAssertEqual(nameMetadataLoads, 3)
  }

  func testUncacheableInstalledResourcesRejectMismatchButKeepUnavailableMetadataFallback() throws {
    let root = try temporaryFixtureDirectory()
    let application = root.appendingPathComponent("Selected.app")
    let plist = application.appendingPathComponent("Contents/Info.plist")
    try writeApplicationFixtureInfo(
      ["CFBundleDisplayName": "Replacement App"], bundleIdentifier: "com.example.resources.b",
      to: plist)
    var dependencies = ApplicationResourcesDependencies.live(workspace: .shared)
    dependencies.installedApplicationURL = { _ in application }
    dependencies.runningDisplayNames = { _ in [] }
    dependencies.resourceProbe = { _, _ in nil }
    var iconLoads = 0
    dependencies.icon = { _ in
      iconLoads += 1
      return NSImage(size: NSSize(width: 16, height: 16))
    }
    let resources = ApplicationResources(dependencies: dependencies)
    let original = "com.example.resources.a"

    XCTAssertNil(resources.displayName(forBundleIdentifier: original))
    XCTAssertNil(resources.icon(forBundleIdentifier: original))
    XCTAssertEqual(iconLoads, 0)

    try FileManager.default.removeItem(at: plist)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: original), "Selected")
    XCTAssertNotNil(resources.icon(forBundleIdentifier: original))
    XCTAssertEqual(iconLoads, 1)
  }

  func testInstalledIconAllowsAnUnreadableOrInvalidIdentifier() throws {
    let application = try temporaryFixtureDirectory(pathExtension: "app")
    let plist = application.appendingPathComponent("Contents/Info.plist")
    let identifier = "com.example.app"
    try writeApplicationFixtureInfo([:], bundleIdentifier: " \n ", to: plist)
    var dependencies = ApplicationResourcesDependencies.live(workspace: .shared)
    dependencies.installedApplicationURL = { _ in application }
    let icon = NSImage()
    var iconLoads = 0
    dependencies.icon = { _ in
      iconLoads += 1
      return icon
    }
    dependencies.installedInfo = { _, _ in
      XCTFail("An available revision should use only the probe's metadata for the icon.")
      return .init()
    }
    let resources = ApplicationResources(dependencies: dependencies)

    XCTAssertTrue(resources.icon(forBundleIdentifier: identifier) === icon)
    try Data("Unreadable plist".utf8).write(to: plist, options: .atomic)
    XCTAssertTrue(resources.icon(forBundleIdentifier: identifier) === icon)
    XCTAssertEqual(iconLoads, 2)
  }

  func testInstalledDisplayNameUsesTheMetadataThatValidatedTheIdentifier() throws {
    let application = try temporaryFixtureDirectory(pathExtension: "app")
    let plist = application.appendingPathComponent("Contents/Info.plist")
    let identifier = "com.example.original"
    let replacement = "com.example.replacement"
    try writeApplicationFixtureInfo(
      ["CFBundleDisplayName": "Original"], bundleIdentifier: identifier, to: plist)
    var dependencies = ApplicationResourcesDependencies.live(workspace: .shared)
    dependencies.installedApplicationURL = { _ in application }
    dependencies.runningDisplayNames = { _ in [] }
    let readInfo = dependencies.installedInfo
    dependencies.installedInfo = { url, includeIcon in
      let info = readInfo(url, includeIcon)
      if info.bundleIdentifier == identifier {
        do {
          try writeApplicationFixtureInfo(
            ["CFBundleDisplayName": "Replacement"], bundleIdentifier: replacement, to: plist,
            options: .atomic)
        } catch {
          XCTFail("Could not replace the fixture's metadata: \(error)")
        }
      }
      return info
    }
    let resources = ApplicationResources(dependencies: dependencies)

    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier), "Original")
    XCTAssertNil(resources.displayName(forBundleIdentifier: identifier))
    XCTAssertEqual(resources.displayName(forBundleIdentifier: replacement), "Replacement")
  }

  func testInstalledResourcesUseAndRefreshMacOSSpecificMetadata() throws {
    let url = try temporaryFixtureDirectory(pathExtension: "app")
    let contents = url.appendingPathComponent("Contents")
    let platformPlist = contents.appendingPathComponent("Info-macos.plist")
    let identifier = "com.example.platform"
    let baseIdentifier = "com.example.base"
    func writeInfo(to plist: URL, identifier: String, name: String) throws {
      try writeApplicationFixtureInfo(
        ["CFBundleDisplayName": name], bundleIdentifier: identifier, to: plist, options: .atomic)
    }
    try writeInfo(
      to: contents.appendingPathComponent("Info.plist"), identifier: baseIdentifier,
      name: "Base Name")
    try writeInfo(to: platformPlist, identifier: identifier, name: "Platform Name")
    let bundle = try XCTUnwrap(Bundle(url: url))
    XCTAssertEqual(bundle.bundleIdentifier, identifier)
    XCTAssertEqual(
      ApplicationBundleDisplayName.selectedInfo(at: url)?.displayName, "Platform Name")

    var dependencies = ApplicationResourcesDependencies.live(workspace: .shared)
    dependencies.runningDisplayNames = { _ in [] }
    // Simulate a registered URL without registering or launching a real application.
    dependencies.installedApplicationURL = { _ in url }
    let icon = NSImage()
    dependencies.icon = { _ in icon }
    let resources = ApplicationResources(dependencies: dependencies)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier), "Platform Name")
    XCTAssertTrue(resources.icon(forBundleIdentifier: identifier) === icon)
    XCTAssertNil(resources.displayName(forBundleIdentifier: baseIdentifier))
    XCTAssertNil(resources.icon(forBundleIdentifier: baseIdentifier))

    try writeInfo(to: platformPlist, identifier: identifier, name: "Renamed App")
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier), "Renamed App")

    try FileManager.default.removeItem(at: platformPlist)
    XCTAssertNil(resources.displayName(forBundleIdentifier: identifier))
    XCTAssertNil(resources.icon(forBundleIdentifier: identifier))
    XCTAssertEqual(resources.displayName(forBundleIdentifier: baseIdentifier), "Base Name")
    XCTAssertTrue(resources.icon(forBundleIdentifier: baseIdentifier) === icon)
  }

  func testLifecycleInvalidationRefreshesOnlyMatchingResourcesBeforePostReturns() throws {
    let workspace = TestApplicationEventNotificationCenter()
    let target = "com.example.target"
    let unrelated = "com.example.unrelated"
    var displayName = "Original"
    let resources = observedResources(workspace: workspace, displayName: { displayName })
    var targetIcon = try XCTUnwrap(resources.icon(forBundleIdentifier: target))
    let unrelatedIcon = try XCTUnwrap(resources.icon(forBundleIdentifier: unrelated))
    XCTAssertEqual(resources.displayName(forBundleIdentifier: target), "Original")
    XCTAssertEqual(resources.displayName(forBundleIdentifier: unrelated), "Original")

    displayName = "Updated"
    for invalid in ["", " \n", "com.example\0.app"] {
      workspace.post(
        name: NSWorkspace.didLaunchApplicationNotification, object: nil,
        userInfo: [NSWorkspace.applicationUserInfoKey: ResourceNotificationApplication(invalid)])
      XCTAssertEqual(resources.displayName(forBundleIdentifier: target), "Original")
      XCTAssertEqual(resources.displayName(forBundleIdentifier: unrelated), "Original")
      XCTAssertTrue(resources.icon(forBundleIdentifier: target) === targetIcon)
      XCTAssertTrue(resources.icon(forBundleIdentifier: unrelated) === unrelatedIcon)
    }

    let application = ResourceNotificationApplication("\u{2003}\(target)\n")
    for lifecycle in [ApplicationEvent.Lifecycle.launched, .terminated] {
      displayName = lifecycle.rawValue
      workspace.post(
        name: lifecycle.notificationName, object: nil,
        userInfo: [NSWorkspace.applicationUserInfoKey: application])
      XCTAssertEqual(resources.displayName(forBundleIdentifier: target), displayName)
      let refreshedIcon = try XCTUnwrap(resources.icon(forBundleIdentifier: target))
      XCTAssertFalse(refreshedIcon === targetIcon, lifecycle.rawValue)
      targetIcon = refreshedIcon
      XCTAssertEqual(resources.displayName(forBundleIdentifier: unrelated), "Original")
      XCTAssertTrue(resources.icon(forBundleIdentifier: unrelated) === unrelatedIcon)
    }
  }

  func testUnidentifiedLifecycleAndLocaleInvalidationClearAllResourcesAndObserversRelease() throws {
    let workspace = TestApplicationEventNotificationCenter()
    let locale = TestApplicationEventNotificationCenter()
    let identifiers = ["com.example.first", "com.example.second"]
    var displayName = "Original"
    var resources: ApplicationResources? = observedResources(
      workspace: workspace, locale: locale, displayName: { displayName })
    weak let released = resources
    XCTAssertEqual(workspace.observerCount, 2)
    XCTAssertEqual(locale.observerCount, 1)
    for identifier in identifiers {
      XCTAssertEqual(resources?.displayName(forBundleIdentifier: identifier), "Original")
    }

    func assertResourcesReload(_ name: String, after post: () -> Void) throws {
      let previousIcons = try identifiers.map { identifier in
        try XCTUnwrap(resources?.icon(forBundleIdentifier: identifier))
      }
      displayName = name
      post()
      for (identifier, previousIcon) in zip(identifiers, previousIcons) {
        XCTAssertEqual(resources?.displayName(forBundleIdentifier: identifier), name)
        let icon = try XCTUnwrap(resources?.icon(forBundleIdentifier: identifier))
        XCTAssertFalse(icon === previousIcon, name)
      }
    }

    let applicationKey = NSWorkspace.applicationUserInfoKey
    let payloads: [(String, [AnyHashable: Any]?)] = [
      ("Missing userInfo", nil),
      ("Missing application", [:]),
      ("Malformed application", [applicationKey: "Not a running application"]),
      ("Missing bundle identifier", [applicationKey: ResourceNotificationApplication(nil)]),
    ]
    for (name, userInfo) in payloads {
      try assertResourcesReload(name) {
        workspace.post(
          name: NSWorkspace.didTerminateApplicationNotification, object: nil, userInfo: userInfo)
      }
    }
    try assertResourcesReload("Locale changed") {
      locale.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
    }
    resources = nil
    XCTAssertNil(released)
    XCTAssertEqual(workspace.observerCount, 0)
    XCTAssertEqual(locale.observerCount, 0)
  }

  private func observedResources(
    workspace: NotificationCenter, locale: NotificationCenter? = nil,
    displayName: @escaping () -> String
  ) -> ApplicationResources {
    ApplicationResources(
      dependencies: ApplicationResourcesDependencies(
        runningDisplayNames: { _ in [] },
        installedApplicationURL: { URL(fileURLWithPath: "/\($0).app") },
        displayName: { _, _ in displayName() },
        icon: { _ in NSImage() },
        resourceProbe: { _, _ in .init(revision: "1") }), workspaceNotificationCenter: workspace,
      localeNotificationCenter: locale)
  }

  func testNativeRevisionReadsChangedPlistBytesWithinOneSecond() throws {
    let root = try temporaryFixtureDirectory(pathExtension: "app")
    let plist = root.appendingPathComponent("Contents/Info.plist")
    func write(_ name: String, time: TimeInterval) throws {
      try writeApplicationFixtureInfo(
        ["CFBundleDisplayName": name], bundleIdentifier: "com.example.app", to: plist)
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: plist.path)
    }
    try write("First Name", time: 1000.001)
    var dependencies = ApplicationResourcesDependencies.live(workspace: .shared)
    dependencies.runningDisplayNames = { _ in [] }
    dependencies.installedApplicationURL = { _ in root }
    let resources = ApplicationResources(dependencies: dependencies)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: "com.example.app"), "First Name")
    try write("Other Name", time: 1000.002)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: "com.example.app"), "Other Name")
  }

  func testIconRevisionsDoNotReloadCachedDisplayNames() throws {
    let root = try temporaryFixtureDirectory(pathExtension: "app")
    let directory = root.appendingPathComponent("Contents/Resources")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let plist = root.appendingPathComponent("Contents/Info.plist")
    func writeInfo(icon: String) throws {
      try writeApplicationFixtureInfo(
        ["CFBundleIconFile": icon, "CFBundleDisplayName": "Fixture Name"],
        bundleIdentifier: "com.example.app", to: plist)
    }
    // Icon fixture bytes are used only for metadata and are never decoded as images.
    try Data([0]).write(to: directory.appendingPathComponent("First.icns"))
    let assets = directory.appendingPathComponent("Assets.car")
    try Data([2]).write(to: assets)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: assets.path)
    let other = directory.appendingPathComponent("Other.icns")
    try Data([1]).write(to: other)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: other.path)
    try writeInfo(icon: "First.icns")
    let bundle = try XCTUnwrap(Bundle(url: root))
    XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String, "First.icns")
    let identifier = try ApplicationIdentifier(kind: .bundle, value: "com.example.app")
    var dependencies = ApplicationResourcesDependencies.live(workspace: .shared)
    XCTAssertNotNil(dependencies.resourceProbe(root, true))
    try writeInfo(icon: "/Other")
    let updated = try XCTUnwrap(dependencies.resourceProbe(root, true))
    XCTAssertEqual(updated.bundleIdentifier, identifier.value)
    dependencies.runningDisplayNames = { _ in [] }
    dependencies.installedApplicationURL = { _ in root }
    let loadDisplayName = dependencies.displayName
    var nameLoads = 0
    dependencies.displayName = { url, info in
      nameLoads += 1
      return loadDisplayName(url, info)
    }
    let resources = ApplicationResources(dependencies: dependencies)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier.value), "Fixture Name")
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1001)], ofItemAtPath: other.path)
    let changed = try XCTUnwrap(dependencies.resourceProbe(root, true))
    XCTAssertNotEqual(updated.revision, changed.revision)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier.value), "Fixture Name")
    XCTAssertEqual(nameLoads, 1)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1001)], ofItemAtPath: assets.path)
    let assetChanged = try XCTUnwrap(dependencies.resourceProbe(root, true))
    XCTAssertNotEqual(changed.revision, assetChanged.revision)
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier.value), "Fixture Name")
    XCTAssertEqual(nameLoads, 1)
  }

}

private final class ResourceNotificationApplication: NSRunningApplication, @unchecked Sendable {
  override var bundleIdentifier: String? { identifier }

  private let identifier: String?

  init(_ identifier: String?) {
    self.identifier = identifier
    super.init()
  }
}
