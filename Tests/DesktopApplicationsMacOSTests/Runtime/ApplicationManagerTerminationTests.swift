import DesktopApplications
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationManagerTerminationTests: XCTestCase {
  func testTerminateApplicationBySnapshotUsesProcessIdentifier() {
    let application = FakeRuntimeRunningApplication(processIdentifier: 456)
    let runtime = applicationRuntimeReturningRunningApplication(application, for: 456)
    let snapshot = applicationRuntimeSnapshot()

    let result = runtime.terminateApplication(snapshot)

    XCTAssertEqual(result, .requestAccepted)
    assertTerminationRequests(application, graceful: 1, forced: 0)
  }

  func testForceTerminateApplicationBySnapshotForceTerminatesMatchingApplication() {
    let application = FakeRuntimeRunningApplication(processIdentifier: 456)
    let runtime = applicationRuntimeReturningRunningApplication(application, for: 456)
    let snapshot = applicationRuntimeSnapshot()

    let result = runtime.terminateApplication(snapshot, mode: .forced)

    XCTAssertEqual(result, .requestAccepted)
    assertTerminationRequests(application, graceful: 0, forced: 1)
  }

  func testTerminateApplicationBySnapshotReportsTerminationRequestRejection() {
    let application = FakeRuntimeRunningApplication(
      processIdentifier: 456,
      gracefulTerminationRequestAccepted: false
    )
    let runtime = applicationRuntimeReturningRunningApplication(application, for: 456)
    let snapshot = applicationRuntimeSnapshot()

    XCTAssertEqual(
      runtime.terminateApplication(snapshot),
      .failed(.requestRejected)
    )
    assertTerminationRequests(application, graceful: 1, forced: 0)
  }

  func testForceTerminateApplicationBySnapshotReportsTerminationRequestRejection() {
    let application = FakeRuntimeRunningApplication(
      processIdentifier: 456,
      forcedTerminationRequestAccepted: false
    )
    let runtime = applicationRuntimeReturningRunningApplication(application, for: 456)
    let snapshot = applicationRuntimeSnapshot()

    XCTAssertEqual(
      runtime.terminateApplication(snapshot, mode: .forced),
      .failed(.requestRejected)
    )
    assertTerminationRequests(application, graceful: 0, forced: 1)
  }
}
