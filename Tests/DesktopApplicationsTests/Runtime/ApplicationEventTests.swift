import DesktopApplications
import XCTest

final class ApplicationEventTests: XCTestCase {
  func testLifecycleAllCasesListsLifecycleOrder() {
    XCTAssertEqual(
      ApplicationEvent.Lifecycle.allCases,
      [.launched, .terminated, .activated, .deactivated]
    )
  }

  func testHashableUsesValueEquality() {
    let snapshot = applicationProcessSnapshot()
    let event = ApplicationEvent(lifecycle: .activated, application: snapshot)
    let equalEvent = ApplicationEvent(lifecycle: .activated, application: snapshot)
    let otherApplication = ApplicationEvent(
      lifecycle: .activated, application: applicationProcessSnapshot(processIdentifier: 456))
    let otherLifecycle = ApplicationEvent(lifecycle: .deactivated, application: snapshot)

    XCTAssertEqual(event, equalEvent)
    XCTAssertNotEqual(event, otherApplication)
    XCTAssertNotEqual(event, otherLifecycle)
    XCTAssertEqual(Set([event, equalEvent, otherApplication, otherLifecycle]).count, 3)
  }
}
