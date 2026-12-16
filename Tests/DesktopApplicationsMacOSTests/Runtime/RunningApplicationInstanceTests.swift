import AppKit
import Synchronization
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class RunningApplicationInstanceTests: XCTestCase {
  func testPIDCaptureRejectsInvalidProcessIdentifiersOffTheMainActor() async {
    let rejected = await Task.detached {
      RunningApplicationInstance.capture(processIdentifier: 0) == nil
        && RunningApplicationInstance.capture(processIdentifier: -1) == nil
    }.value
    XCTAssertTrue(rejected)
  }

  func testFrontmostCaptureRequiresALiveProcessWithALaunchDate() {
    let workspace = InstanceWorkspace()
    XCTAssertNil(RunningApplicationInstance.captureFrontmost(in: workspace))

    for application in [InstanceApplication(pid: 0), InstanceApplication(launchDate: nil)] {
      workspace.setFrontmost(application)
      XCTAssertNil(RunningApplicationInstance.captureFrontmost(in: workspace))
    }
    let terminated = InstanceApplication()
    terminated.markTerminated()
    workspace.setFrontmost(terminated)
    XCTAssertNil(RunningApplicationInstance.captureFrontmost(in: workspace))
  }

  func testFrontmostMatchRequiresTheExactLaunchDateAndALiveRecordedApplication() throws {
    let workspace = InstanceWorkspace()
    let identifier = " com.example.Cafe\u{301} "
    let recorded = InstanceApplication(bundleIdentifier: identifier)
    workspace.setFrontmost(recorded)
    let instance = try XCTUnwrap(
      RunningApplicationInstance.captureFrontmost(in: workspace))
    XCTAssertEqual(instance.processIdentifier, 42)
    XCTAssertTrue(try XCTUnwrap(instance.bundleIdentifier).utf8.elementsEqual(identifier.utf8))

    workspace.setFrontmost(InstanceApplication(bundleIdentifier: "com.example.other"))
    XCTAssertTrue(instance.isCurrentFrontmost(in: workspace))
    let terminated = InstanceApplication()
    terminated.markTerminated()
    let differentDate = Date(timeIntervalSinceReferenceDate: (100.0).nextUp)
    for application in [
      InstanceApplication(pid: 43), InstanceApplication(launchDate: differentDate),
      InstanceApplication(launchDate: nil), terminated, nil,
    ] {
      workspace.setFrontmost(application)
      XCTAssertFalse(instance.isCurrentFrontmost(in: workspace))
    }

    workspace.setFrontmost(InstanceApplication())
    recorded.markTerminated()
    XCTAssertFalse(instance.isCurrentFrontmost(in: workspace))
  }

  func testInstanceCopiesKeepTheRecordedApplicationAlive() throws {
    let workspace = InstanceWorkspace()
    weak var recorded: InstanceApplication?
    var original: RunningApplicationInstance? = try autoreleasepool {
      let application = InstanceApplication(bundleIdentifier: nil)
      recorded = application
      workspace.setFrontmost(application)
      defer { workspace.setFrontmost(nil) }
      return try XCTUnwrap(RunningApplicationInstance.captureFrontmost(in: workspace))
    }
    var copy = original
    original = nil
    XCTAssertNotNil(recorded)
    XCTAssertEqual(copy?.processIdentifier, 42)
    XCTAssertNil(copy?.bundleIdentifier)
    copy = nil
    XCTAssertNil(recorded)
  }
}

private final class InstanceWorkspace: NSWorkspace, @unchecked Sendable {
  private let frontmost = Mutex<NSRunningApplication?>(nil)

  override var frontmostApplication: NSRunningApplication? { frontmost.withLock { $0 } }

  func setFrontmost(_ application: NSRunningApplication?) {
    frontmost.withLock { $0 = application }
  }
}

private final class InstanceApplication: NSRunningApplication, @unchecked Sendable {
  private let pid: pid_t
  private let identifier: String?
  private let date: Date?
  private let terminationState = Mutex(false)

  override var processIdentifier: pid_t { pid }
  override var bundleIdentifier: String? { identifier }
  override var launchDate: Date? { date }
  override var isTerminated: Bool { terminationState.withLock { $0 } }

  init(
    pid: pid_t = 42, launchDate: Date? = Date(timeIntervalSinceReferenceDate: 100),
    bundleIdentifier: String? = "com.example.app"
  ) {
    self.pid = pid
    identifier = bundleIdentifier
    date = launchDate
    super.init()
  }

  func markTerminated() { terminationState.withLock { $0 = true } }
}
