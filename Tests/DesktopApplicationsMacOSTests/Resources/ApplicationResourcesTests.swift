import AppKit
import DesktopApplicationsMacOS
import XCTest

@MainActor
final class ApplicationResourcesTests: XCTestCase {
  func testRemovedInstallationReturnsNoResourcesAndReinstallationIsReadFresh() throws {
    let root = try temporaryFixtureDirectory()
    let application = root.appendingPathComponent("Fixture.app")
    let identifier = "com.example.resources.fixture.\(UUID().uuidString)"
    func install(_ name: String) throws {
      try writeApplicationFixtureInfo(
        ["CFBundleDisplayName": name], bundleIdentifier: identifier,
        to: application.appendingPathComponent("Contents/Info.plist"))
    }
    try install("インストール済み")
    // Keep a stale registry location after removal without registering a fixture app.
    let workspace = RegistrationWorkspace(bundleIdentifier: identifier, preferred: application)
    let resources = ApplicationResources(workspace: workspace)
    XCTAssertEqual(
      resources.displayName(forBundleIdentifier: " \(identifier)\n"), "インストール済み")
    XCTAssertNotNil(resources.icon(forBundleIdentifier: identifier))

    try FileManager.default.removeItem(at: application)
    XCTAssertNil(resources.displayName(forBundleIdentifier: identifier))
    XCTAssertNil(resources.icon(forBundleIdentifier: identifier))

    try install("Reinstalled Copy")
    XCTAssertEqual(resources.displayName(forBundleIdentifier: identifier), "Reinstalled Copy")
    XCTAssertNotNil(resources.icon(forBundleIdentifier: identifier))
    XCTAssertEqual(workspace.lookedUpBundleIdentifiers, Array(repeating: identifier, count: 6))
  }

  func testInjectedWorkspaceSuppliesIconsAndObserversUntilResourcesAreReleased() throws {
    let application = try temporaryFixtureDirectory(pathExtension: "app")
    let identifier = "com.example.resources.fixture.\(UUID().uuidString)"
    try writeApplicationFixtureInfo(
      ["CFBundleDisplayName": "Fixture"], bundleIdentifier: identifier,
      to: application.appendingPathComponent("Contents/Info.plist"))
    let center = TestApplicationEventNotificationCenter()
    var workspace: ResourceWorkspace? = ResourceWorkspace(application: application, center: center)
    weak let retainedWorkspace = workspace
    var resources: ApplicationResources? = ApplicationResources(workspace: try XCTUnwrap(workspace))
    workspace = nil
    XCTAssertNotNil(retainedWorkspace)
    XCTAssertEqual(center.observerCount, 2)

    let icon = try XCTUnwrap(resources?.icon(forBundleIdentifier: identifier))
    XCTAssertTrue(resources?.icon(forBundleIdentifier: identifier) === icon)
    resources?.invalidate(bundleIdentifier: "\(identifier)\0")
    XCTAssertTrue(resources?.icon(forBundleIdentifier: identifier) === icon)
    resources?.invalidate(bundleIdentifier: " \(identifier)\n")
    let refreshedIcon = try XCTUnwrap(resources?.icon(forBundleIdentifier: identifier))
    XCTAssertFalse(refreshedIcon === icon)

    center.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
    let observedIcon = try XCTUnwrap(resources?.icon(forBundleIdentifier: identifier))
    XCTAssertFalse(observedIcon === refreshedIcon)
    resources?.invalidate()
    let clearedIcon = try XCTUnwrap(resources?.icon(forBundleIdentifier: identifier))
    XCTAssertFalse(clearedIcon === observedIcon)

    resources = nil
    XCTAssertEqual(center.observerCount, 0)
    XCTAssertEqual(icon.size, NSSize(width: 16, height: 16))
    XCTAssertEqual(clearedIcon.size, NSSize(width: 16, height: 16))
  }
}

private final class ResourceWorkspace: NSWorkspace {
  private let application: URL
  private let center: NotificationCenter

  init(application: URL, center: NotificationCenter) {
    self.application = application
    self.center = center
    super.init()
  }

  override var notificationCenter: NotificationCenter { center }

  override func urlForApplication(withBundleIdentifier _: String) -> URL? {
    application
  }

  override func icon(forFile _: String) -> NSImage {
    NSImage(size: NSSize(width: 16, height: 16))
  }
}
