import AppKit
import DesktopApplications
import DesktopApplicationsMacOS
import XCTest

@MainActor
final class ApplicationManagerQueryTests: XCTestCase {
  func testCurrentAndPIDQueriesMatchAppKit() {
    let manager = ApplicationManager()
    let current = NSRunningApplication.current
    XCTAssertEqual(manager.currentApplication(), liveSnapshot(current))

    let pid = ProcessInfo.processInfo.processIdentifier
    let running = NSRunningApplication(processIdentifier: pid)
    XCTAssertEqual(manager.runningApplication(processIdentifier: pid), liveSnapshot(running))
    for invalidPID in [pid_t(0), -1] {
      XCTAssertNil(manager.runningApplication(processIdentifier: invalidPID))
    }
  }

  func testWorkspaceQueriesReturnLiveSnapshotsInOrder() throws {
    let first = ApplicationSnapshot(
      processIdentifier: 707, bundleIdentifier: "com.example.first", displayName: "First",
      startTime: 4_250_000)
    let second = ApplicationSnapshot(processIdentifier: 123, displayName: "")
    let third = ApplicationSnapshot(processIdentifier: 456)
    let workspace = RunningApplicationWorkspace(applications: [
      FixtureApplication(first),
      FixtureApplication(ApplicationSnapshot(processIdentifier: 0)),
      FixtureApplication(second, policy: .accessory),
      FixtureApplication(ApplicationSnapshot(processIdentifier: 234, isTerminated: true)),
      FixtureApplication(third),
    ])
    let manager = ApplicationManager(workspace: workspace)
    let unrecognizedPolicy = try XCTUnwrap(NSApplication.ActivationPolicy(rawValue: -1))

    XCTAssertEqual(manager.runningApplications(), [first, second, third])
    XCTAssertEqual(manager.runningApplications(activationPolicy: .regular), [first, third])
    XCTAssertEqual(manager.runningApplications(activationPolicy: .accessory), [second])
    XCTAssertTrue(manager.runningApplications(activationPolicy: unrecognizedPolicy).isEmpty)
  }

  func testBundleQueriesRejectInvalidIdentifiers() {
    let manager = ApplicationManager()
    for identifier in [" \t", "com.example.\0app"] {
      XCTAssertTrue(manager.runningApplications(bundleIdentifier: identifier).isEmpty)
    }
  }

  func testFrontmostQueriesUseTheSuppliedWorkspace() {
    let frontmost = ApplicationSnapshot(
      processIdentifier: 321, bundleIdentifier: "com.example.frontmost", displayName: "Frontmost",
      startTime: 25_250_000)
    let manager = ApplicationManager(
      workspace: RunningApplicationWorkspace(frontmost: FixtureApplication(frontmost)))

    XCTAssertEqual(manager.frontmostApplication(), frontmost)
    XCTAssertEqual(manager.frontmostApplicationBundleIdentifier(), frontmost.bundleIdentifier)
  }

  func testFrontmostIdentifierPreservesRecordedSpellingAndReadsNoOtherMetadata() throws {
    let identifier = " com.example.Cafe\u{301} "
    let snapshot = ApplicationSnapshot(processIdentifier: 123, bundleIdentifier: identifier)
    let manager = ApplicationManager(
      workspace: RunningApplicationWorkspace(frontmost: BundleIdentifierOnlyApplication(snapshot)))

    let result = try XCTUnwrap(manager.frontmostApplicationBundleIdentifier())
    XCTAssertTrue(result.utf8.elementsEqual(identifier.utf8))

    let missingIdentifier = ApplicationManager(
      workspace: RunningApplicationWorkspace(
        frontmost: BundleIdentifierOnlyApplication(ApplicationSnapshot(processIdentifier: 123))))
    XCTAssertNil(missingIdentifier.frontmostApplicationBundleIdentifier())
  }

  func testFrontmostQueriesRejectMissingAndNonliveApplications() {
    let candidates: [NSRunningApplication?] = [
      nil,
      FixtureApplication(
        ApplicationSnapshot(processIdentifier: 0, bundleIdentifier: "com.example")),
      FixtureApplication(
        ApplicationSnapshot(
          processIdentifier: 321, bundleIdentifier: "com.example", isTerminated: true)),
    ]
    for candidate in candidates {
      let manager = ApplicationManager(workspace: RunningApplicationWorkspace(frontmost: candidate))
      XCTAssertNil(manager.frontmostApplication())
      XCTAssertNil(manager.frontmostApplicationBundleIdentifier())
    }
  }

  func testRegistrationQueriesUseTheSuppliedWorkspaceInNativeOrder() {
    let identifier = "com.example.app"
    let preferred = URL(fileURLWithPath: "/Applications/Preferred.app", isDirectory: true)
    let other = URL(fileURLWithPath: "/Applications/Other Copy.app", isDirectory: true)
    let workspace = RegistrationWorkspace(
      bundleIdentifier: identifier, preferred: preferred, registered: [other, preferred])
    let manager = ApplicationManager(workspace: workspace)

    XCTAssertEqual(
      manager.installedApplicationURL(bundleIdentifier: "\u{2003}\(identifier)\n"), preferred)
    XCTAssertEqual(
      manager.installedApplicationURLs(bundleIdentifier: "\t\(identifier) "), [other, preferred])
    XCTAssertNil(manager.installedApplicationURL(bundleIdentifier: "com.example.missing"))
    XCTAssertTrue(manager.installedApplicationURLs(bundleIdentifier: "com.example.missing").isEmpty)
    for invalid in [" \n", "com.example.\0app"] {
      XCTAssertNil(manager.installedApplicationURL(bundleIdentifier: invalid))
      XCTAssertTrue(manager.installedApplicationURLs(bundleIdentifier: invalid).isEmpty)
    }
    XCTAssertEqual(
      workspace.lookedUpBundleIdentifiers,
      [identifier, identifier, "com.example.missing", "com.example.missing"])
  }

  private func liveSnapshot(_ application: NSRunningApplication?) -> ApplicationSnapshot? {
    guard let application, application.processIdentifier > 0, !application.isTerminated else {
      return nil
    }
    return ApplicationSnapshot(runningApplication: application)
  }
}

private final class RunningApplicationWorkspace: NSWorkspace, @unchecked Sendable {
  private let applications: [NSRunningApplication]
  private let frontmost: NSRunningApplication?

  init(applications: [NSRunningApplication] = [], frontmost: NSRunningApplication? = nil) {
    self.applications = applications
    self.frontmost = frontmost
    super.init()
  }

  override var runningApplications: [NSRunningApplication] { applications }
  override var frontmostApplication: NSRunningApplication? { frontmost }
}

private final class BundleIdentifierOnlyApplication: FixtureApplication, @unchecked Sendable {
  override var localizedName: String? {
    XCTFail("Reading the bundle identifier should skip the display name.")
    return nil
  }

  override var launchDate: Date? {
    XCTFail("Reading the bundle identifier should skip the launch token.")
    return nil
  }
}
