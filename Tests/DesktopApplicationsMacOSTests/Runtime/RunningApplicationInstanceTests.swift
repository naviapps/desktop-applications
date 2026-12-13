import Foundation
import Synchronization
import XCTest

@testable import DesktopApplicationsMacOS

final class RunningApplicationInstanceTests: XCTestCase {
  func testCaptureRequiresTheRequestedLiveProcessAndItsLaunchDate() {
    XCTAssertNil(RunningApplicationInstance(processIdentifier: 0, application: Record(pid: 0)))
    XCTAssertNil(RunningApplicationInstance(processIdentifier: 42, application: nil))
    XCTAssertNil(RunningApplicationInstance(processIdentifier: 42, application: Record(pid: 43)))
    XCTAssertNil(
      RunningApplicationInstance(processIdentifier: 42, application: Record(launchDate: nil)))
    XCTAssertNil(
      RunningApplicationInstance(processIdentifier: 42, application: Record(terminated: true)))
  }

  func testMatchRequiresTheExactLaunchDateAndRejectsMissingOrTerminatedRecords() throws {
    let recorded = Record()
    let instance = try XCTUnwrap(
      RunningApplicationInstance(processIdentifier: 42, application: recorded))
    XCTAssertEqual(instance.processIdentifier, 42)
    XCTAssertEqual(instance.bundleIdentifier, recorded.bundleIdentifier)
    XCTAssertTrue(instance.matches(Record()))
    XCTAssertFalse(instance.matches(Record(pid: 43)))
    XCTAssertFalse(
      instance.matches(Record(launchDate: Date(timeIntervalSinceReferenceDate: (100.0).nextUp))))
    XCTAssertFalse(instance.matches(Record(launchDate: nil)))
    XCTAssertFalse(instance.matches(Record(terminated: true)))
    XCTAssertFalse(instance.matches(nil))

    recorded.terminate()
    XCTAssertFalse(instance.matches(Record()))
  }
}

private final class Record: RunningApplicationInstanceRecord {
  let processIdentifier: pid_t
  let bundleIdentifier: String? = "com.example.app"
  let launchDate: Date?
  private let terminated: Mutex<Bool>

  var isTerminated: Bool { terminated.withLock { $0 } }

  init(
    pid: pid_t = 42, launchDate: Date? = Date(timeIntervalSinceReferenceDate: 100),
    terminated: Bool = false
  ) {
    processIdentifier = pid
    self.launchDate = launchDate
    self.terminated = Mutex(terminated)
  }

  func terminate() { terminated.withLock { $0 = true } }
}
