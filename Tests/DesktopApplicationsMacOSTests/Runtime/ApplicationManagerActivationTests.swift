import AppKit
import DesktopApplications
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationManagerActivationTests: XCTestCase {
  func testActivateCurrentApplicationActivatesCurrentApplication() {
    let application = FakeRuntimeRunningApplication()
    let runtime = applicationRuntimeReturningCurrentApplication(
      application,
      unexpectedProcessLookupMessage:
        "Current application activation should not perform a process lookup."
    )

    let result = runtime.activateCurrentApplication(options: [.activateAllWindows])

    XCTAssertEqual(result, .requestAccepted)
    assertActivationOptions(application, [.activateAllWindows])
  }

  func testActivateCurrentApplicationRejectsMissingApplication() {
    let runtime = applicationRuntimeReturningCurrentApplication(
      nil,
      unexpectedProcessLookupMessage:
        "Current application activation should not perform a process lookup."
    )

    XCTAssertEqual(
      runtime.activateCurrentApplication(),
      .failed(.applicationNotFound)
    )
  }

  func testActivateCurrentApplicationRejectsInvalidProcessIdentifier() {
    let application = FakeRuntimeRunningApplication(processIdentifier: 0)
    let runtime = applicationRuntimeReturningCurrentApplication(
      application,
      unexpectedProcessLookupMessage:
        "Current application activation should not perform a process lookup."
    )

    XCTAssertEqual(
      runtime.activateCurrentApplication(),
      .failed(.invalidProcessIdentifier)
    )
    assertActivationOptions(application, [])
  }

  func testActivateCurrentApplicationRejectsTerminatedApplication() {
    let application = FakeRuntimeRunningApplication(isTerminated: true)
    let runtime = applicationRuntimeReturningCurrentApplication(
      application,
      unexpectedProcessLookupMessage:
        "Current application activation should not perform a process lookup."
    )

    XCTAssertEqual(
      runtime.activateCurrentApplication(),
      .failed(.applicationTerminated)
    )
    assertActivationOptions(application, [])
  }

  func testActivateCurrentApplicationReportsActivationRequestRejection() {
    let application = FakeRuntimeRunningApplication(activationRequestAccepted: false)
    let runtime = applicationRuntimeReturningCurrentApplication(
      application,
      unexpectedProcessLookupMessage:
        "Current application activation should not perform a process lookup."
    )

    XCTAssertEqual(
      runtime.activateCurrentApplication(),
      .failed(.requestRejected)
    )
    assertActivationOptions(application, [[]])
  }

  func testActivateApplicationBySnapshotUsesProcessIdentifier() {
    let application = FakeRuntimeRunningApplication(processIdentifier: 456)
    let runtime = applicationRuntimeReturningRunningApplication(application, for: 456)
    let snapshot = applicationRuntimeSnapshot()

    let result = runtime.activateApplication(snapshot)

    XCTAssertEqual(result, .requestAccepted)
    assertActivationOptions(application, [[]])
  }

  func testActivateApplicationBySnapshotForwardsOptions() {
    let application = FakeRuntimeRunningApplication(processIdentifier: 456)
    let runtime = applicationRuntimeReturningRunningApplication(application, for: 456)
    let snapshot = applicationRuntimeSnapshot()

    let result = runtime.activateApplication(snapshot, options: [.activateAllWindows])

    XCTAssertEqual(result, .requestAccepted)
    assertActivationOptions(application, [.activateAllWindows])
  }

  func testActivateApplicationBySnapshotReportsActivationRequestRejection() {
    let application = FakeRuntimeRunningApplication(
      processIdentifier: 456,
      activationRequestAccepted: false
    )
    let runtime = applicationRuntimeReturningRunningApplication(application, for: 456)
    let snapshot = applicationRuntimeSnapshot()

    XCTAssertEqual(
      runtime.activateApplication(snapshot),
      .failed(.requestRejected)
    )
    assertActivationOptions(application, [[]])
  }
}
