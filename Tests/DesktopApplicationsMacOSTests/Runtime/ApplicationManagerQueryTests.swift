import AppKit
import DesktopApplications
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationManagerQueryTests: XCTestCase {
  func testRuntimeReturnsCurrentApplication() throws {
    let runtime = applicationRuntimeReturningCurrentApplication(
      FakeRuntimeRunningApplication(
        processIdentifier: 456,
        bundleIdentifier: "com.example.current",
        displayName: "Current"
      )
    )

    let application = try XCTUnwrap(runtime.currentApplication())

    assertApplicationSnapshot(
      application,
      processIdentifier: 456,
      bundleIdentifier: "com.example.current",
      displayName: "Current"
    )
  }

  func testRuntimeReturnsNilForMissingCurrentApplication() {
    let runtime = applicationRuntimeReturningCurrentApplication(nil)

    XCTAssertNil(runtime.currentApplication())
  }

  func testRuntimeReturnsNilForTerminatedCurrentApplication() {
    let runtime = applicationRuntimeReturningCurrentApplication(
      FakeRuntimeRunningApplication(isTerminated: true)
    )

    XCTAssertNil(runtime.currentApplication())
  }

  func testRuntimeReturnsNilForInvalidCurrentApplicationProcessIdentifier() {
    let runtime = applicationRuntimeReturningCurrentApplication(
      FakeRuntimeRunningApplication(processIdentifier: 0)
    )

    XCTAssertNil(runtime.currentApplication())
  }

  func testRuntimeReturnsNilForNegativeCurrentApplicationProcessIdentifier() {
    let runtime = applicationRuntimeReturningCurrentApplication(
      FakeRuntimeRunningApplication(processIdentifier: -1)
    )

    XCTAssertNil(runtime.currentApplication())
  }

  func testRuntimeReturnsRunningApplicationSnapshot() throws {
    let runtime = applicationRuntimeReturningRunningApplication(
      { processIdentifier in
        FakeRuntimeRunningApplication(
          processIdentifier: processIdentifier,
          bundleIdentifier: "com.example.running",
          displayName: "Running"
        )
      },
      for: 789
    )

    let application = try XCTUnwrap(runtime.runningApplication(processIdentifier: 789))

    assertApplicationSnapshot(
      application,
      processIdentifier: 789,
      bundleIdentifier: "com.example.running",
      displayName: "Running"
    )
  }

  func testRuntimeReturnsNilForMissingRunningApplication() {
    let runtime = applicationRuntimeReturningRunningApplication(nil, for: 789)

    XCTAssertNil(runtime.runningApplication(processIdentifier: 789))
  }

  func testRuntimeReturnsNilForInvalidRunningApplicationProcessIdentifier() {
    let runtime = applicationRuntimeRejectingRunningApplicationLookup(
      "Invalid process identifier should not perform a live lookup."
    )

    XCTAssertNil(runtime.runningApplication(processIdentifier: pid_t(0)))
  }

  func testRuntimeReturnsNilForNegativeRunningApplicationProcessIdentifier() {
    let runtime = applicationRuntimeRejectingRunningApplicationLookup(
      "Negative process identifier should not perform a live lookup."
    )

    XCTAssertNil(runtime.runningApplication(processIdentifier: pid_t(-1)))
  }

  func testRuntimeReturnsNilWhenRunningApplicationProcessIdentifierDoesNotMatchRequest() {
    let runtime = applicationRuntimeReturningRunningApplication(
      FakeRuntimeRunningApplication(processIdentifier: 987),
      for: 789
    )

    XCTAssertNil(runtime.runningApplication(processIdentifier: 789))
  }

  func testRuntimeReturnsNilForTerminatedRunningApplication() {
    let runtime = applicationRuntimeReturningRunningApplication(
      { processIdentifier in
        FakeRuntimeRunningApplication(processIdentifier: processIdentifier, isTerminated: true)
      },
      for: 789
    )

    XCTAssertNil(runtime.runningApplication(processIdentifier: 789))
  }

  func testRuntimeReturnsRunningApplicationsMatchingBundleIdentifier() {
    let runtime = applicationRuntimeReturningRunningApplications([
      FakeRuntimeRunningApplication(processIdentifier: 0),
      FakeRuntimeRunningApplication(processIdentifier: -1),
      FakeRuntimeRunningApplication(processIdentifier: 123, displayName: "First"),
      FakeRuntimeRunningApplication(
        processIdentifier: 456,
        displayName: "Terminated",
        isTerminated: true
      ),
      FakeRuntimeRunningApplication(
        processIdentifier: 567,
        bundleIdentifier: nil,
        displayName: "Missing Bundle"
      ),
      FakeRuntimeRunningApplication(
        processIdentifier: 678,
        bundleIdentifier: "com.example.other",
        displayName: "Other"
      ),
      FakeRuntimeRunningApplication(processIdentifier: 789, displayName: "Second"),
    ])

    let applications = runtime.runningApplications(bundleIdentifier: " \(Self.bundleIdentifier)\n")

    XCTAssertEqual(applications.map(\.processIdentifier), [123, 789])
    XCTAssertEqual(
      applications.map(\.bundleIdentifier),
      [
        Self.bundleIdentifier,
        Self.bundleIdentifier,
      ])
    XCTAssertEqual(applications.map(\.displayName), ["First", "Second"])
    XCTAssertEqual(applications.map(\.isTerminated), [false, false])
  }

  func testRuntimeReturnsEmptyForMissingRunningApplications() {
    let runtime = applicationRuntimeReturningRunningApplications(
      [],
      for: "com.example.missing.app"
    )

    XCTAssertTrue(runtime.runningApplications(bundleIdentifier: "com.example.missing.app").isEmpty)
  }

  func testRuntimeReturnsEmptyForBlankBundleIdentifier() {
    let runtime = applicationRuntimeRejectingRunningApplicationsLookup(
      "Blank bundle identifier should not perform a live lookup."
    )

    XCTAssertTrue(runtime.runningApplications(bundleIdentifier: "   ").isEmpty)
  }

  func testRuntimeCollectsDisplayNamesFromMatchingLiveApplicationsInOrder() {
    let name = "  Localized 名  "
    let runtime = applicationRuntimeReturningRunningApplications([
      FakeRuntimeRunningApplication(processIdentifier: 0, displayName: "Invalid Process"),
      FakeRuntimeRunningApplication(
        processIdentifier: 123, displayName: "Terminated", isTerminated: true),
      FakeRuntimeRunningApplication(
        processIdentifier: 234, bundleIdentifier: "com.example.other", displayName: "Other"),
      FakeRuntimeRunningApplication(processIdentifier: 345, displayName: nil),
      FakeRuntimeRunningApplication(processIdentifier: 456, displayName: ""),
      FakeRuntimeRunningApplication(processIdentifier: 461, displayName: " \n"),
      FakeRuntimeRunningApplication(processIdentifier: 567, displayName: name),
      FakeRuntimeRunningApplication(processIdentifier: 678, displayName: "Second Usable"),
    ])

    XCTAssertEqual(
      runtime.runningDisplayNames(matchingBundleIdentifier: Self.bundleIdentifier),
      [nil, "", " \n", name, "Second Usable"])
  }

  func testRuntimeReturnsFrontmostApplicationSnapshot() throws {
    let runtime = applicationRuntimeReturningFrontmostApplication(
      FakeRuntimeRunningApplication(
        processIdentifier: 321,
        bundleIdentifier: "com.example.frontmost",
        displayName: "Frontmost"
      )
    )

    let frontmost = try XCTUnwrap(runtime.frontmostApplication())

    assertApplicationSnapshot(
      frontmost,
      processIdentifier: 321,
      bundleIdentifier: "com.example.frontmost",
      displayName: "Frontmost"
    )
  }

  func testRuntimeReadsOnlyTheFrontmostBundleIdentifierAfterCheckingLiveness() throws {
    let identifier = " com.example.Cafe\u{301} "
    let runtime = applicationRuntimeReturningFrontmostApplication(
      BundleIdentifierOnlyApplication(bundleIdentifier: identifier))

    let result = try XCTUnwrap(runtime.frontmostApplicationBundleIdentifier())
    XCTAssertTrue(result.utf8.elementsEqual(identifier.utf8))
  }

  func testRuntimeReturnsNilWhenTheLiveFrontmostApplicationHasNoBundleIdentifier() {
    let runtime = applicationRuntimeReturningFrontmostApplication(
      BundleIdentifierOnlyApplication(bundleIdentifier: nil))

    XCTAssertNil(runtime.frontmostApplicationBundleIdentifier())
  }

  func testRuntimeReturnsNilForMissingFrontmostApplication() {
    let runtime = applicationRuntimeReturningFrontmostApplication(nil)

    XCTAssertNil(runtime.frontmostApplication())
    XCTAssertNil(runtime.frontmostApplicationBundleIdentifier())
  }

  func testRuntimeReturnsNilForTerminatedFrontmostApplication() {
    let runtime = applicationRuntimeReturningFrontmostApplication(
      FakeRuntimeRunningApplication(isTerminated: true)
    )

    XCTAssertNil(runtime.frontmostApplication())
    XCTAssertNil(runtime.frontmostApplicationBundleIdentifier())
  }

  func testRuntimeReturnsNilForInvalidFrontmostApplicationProcessIdentifier() {
    let runtime = applicationRuntimeReturningFrontmostApplication(
      FakeRuntimeRunningApplication(processIdentifier: 0)
    )

    XCTAssertNil(runtime.frontmostApplication())
    XCTAssertNil(runtime.frontmostApplicationBundleIdentifier())
  }

  func testRuntimeReturnsNilForNegativeFrontmostApplicationProcessIdentifier() {
    let runtime = applicationRuntimeReturningFrontmostApplication(
      FakeRuntimeRunningApplication(processIdentifier: -1)
    )

    XCTAssertNil(runtime.frontmostApplication())
    XCTAssertNil(runtime.frontmostApplicationBundleIdentifier())
  }

  func testRuntimeReturnsInstalledApplicationURL() {
    let expectedURL = URL(fileURLWithPath: "/Applications/Example.app")
    let runtime = applicationRuntimeReturningInstalledApplicationURL(expectedURL)

    XCTAssertEqual(
      runtime.installedApplicationURL(bundleIdentifier: " \(Self.bundleIdentifier)\n"),
      expectedURL
    )
  }

  func testRuntimeReturnsNilForMissingInstalledApplication() {
    let runtime = applicationRuntimeReturningInstalledApplicationURL(
      nil,
      for: "com.example.missing.app"
    )

    XCTAssertNil(runtime.installedApplicationURL(bundleIdentifier: "com.example.missing.app"))
  }

  func testRuntimeReturnsNilForBlankInstalledApplicationBundleIdentifier() {
    let runtime = applicationRuntimeRejectingInstalledApplicationLookup(
      "Blank bundle identifier should not perform a live lookup."
    )

    XCTAssertNil(runtime.installedApplicationURL(bundleIdentifier: "   "))
  }

  func testLiveRegistrationQueriesUseTheSuppliedWorkspaceInNativeOrder() {
    let workspace = RegistrationWorkspace()
    let manager = ApplicationManager(workspace: workspace)
    let bundleIdentifier = " com.example.app\n"

    XCTAssertEqual(
      manager.installedApplicationURL(bundleIdentifier: bundleIdentifier),
      workspace.preferred)
    XCTAssertEqual(
      manager.installedApplicationURLs(bundleIdentifier: bundleIdentifier),
      [workspace.other, workspace.preferred])
  }

  func testLiveQueriesDistinguishAnExplicitNegativePolicyFromNoFilter() throws {
    let manager = ApplicationManager(workspace: RunningApplicationWorkspace())
    let unrecognizedPolicy = try XCTUnwrap(NSApplication.ActivationPolicy(rawValue: -1))

    XCTAssertEqual(manager.runningApplications().map(\.processIdentifier), [707])
    XCTAssertEqual(
      manager.runningApplications(activationPolicy: .regular).map(\.processIdentifier), [707])
    XCTAssertTrue(manager.runningApplications(activationPolicy: unrecognizedPolicy).isEmpty)
  }

  private static let bundleIdentifier = "com.example.app"

}

private final class RegistrationWorkspace: NSWorkspace, @unchecked Sendable {
  let preferred = URL(fileURLWithPath: "/Applications/Preferred.app", isDirectory: true)
  let other = URL(fileURLWithPath: "/Applications/Other Copy.app", isDirectory: true)

  override func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? {
    bundleIdentifier == "com.example.app" ? preferred : nil
  }

  override func urlsForApplications(withBundleIdentifier bundleIdentifier: String) -> [URL] {
    bundleIdentifier == "com.example.app" ? [other, preferred] : []
  }
}

private final class RunningApplicationWorkspace: NSWorkspace, @unchecked Sendable {
  override var runningApplications: [NSRunningApplication] { [RegularFixtureApplication()] }
}

private final class RegularFixtureApplication: NSRunningApplication, @unchecked Sendable {
  override var processIdentifier: pid_t { 707 }
  override var activationPolicy: NSApplication.ActivationPolicy { .regular }
  override var isTerminated: Bool { false }
  override var bundleIdentifier: String? { "com.example.app" }
  override var localizedName: String? { "Fixture" }
  override var launchDate: Date? { nil }
}

private struct BundleIdentifierOnlyApplication: ApplicationManagerRunningApplication {
  let processIdentifier: pid_t = 123
  let bundleIdentifier: String?
  let isTerminated = false

  var displayName: String? {
    XCTFail("Reading the bundle identifier should skip the display name.")
    return nil
  }

  var startTime: UInt64 {
    XCTFail("Reading the bundle identifier should skip the launch token.")
    return 0
  }

  func activate(options _: NSApplication.ActivationOptions) -> Bool { false }
  func requestGracefulTermination() -> Bool { false }
  func requestForcedTermination() -> Bool { false }
  func requestHide() -> Bool { false }
}
