import AppKit
import DesktopApplications
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationEventsTests: XCTestCase {
  func testApplicationEventsYieldsEveryLifecycleAndSnapshotByDefault() async {
    let lifecycles = ApplicationEvent.Lifecycle.allCases
    let removed = expectation(description: "Workspace observers removed")
    removed.expectedFulfillmentCount = lifecycles.count
    removed.assertForOverFulfill = true
    let center = TestApplicationEventNotificationCenter(observerRemoved: { removed.fulfill() })
    let snapshot = ApplicationSnapshot(
      processIdentifier: 123, bundleIdentifier: " com.example.Cafe\u{301} ",
      displayName: "Recorded 名",
      startTime: 4_250_000)
    let terminatedSnapshot = ApplicationSnapshot(
      identity: snapshot.identity, identifier: snapshot.identifier,
      displayName: snapshot.displayName,
      isTerminated: true)
    let application = FixtureApplication(snapshot)
    let terminatedApplication = FixtureApplication(terminatedSnapshot)
    let stream = applicationRuntime(notificationCenter: center).events()
    XCTAssertEqual(center.observerCount, lifecycles.count)

    for lifecycle in lifecycles {
      center.post(
        name: lifecycle.notificationName, object: nil,
        userInfo: [
          NSWorkspace.applicationUserInfoKey: lifecycle == .terminated
            ? terminatedApplication : application
        ])
    }

    let events = await bufferedValues(
      from: stream, count: lifecycles.count, description: "All lifecycles",
      removedObservers: [removed])
    XCTAssertEqual(
      events,
      lifecycles.map {
        ApplicationEvent(
          lifecycle: $0, application: $0 == .terminated ? terminatedSnapshot : snapshot)
      })
    XCTAssertEqual(center.observerCount, 0)
  }

  func testFilteredLifecycleEventsBufferOnlySelectedWorkspaceNotifications() async {
    let removed = expectation(description: "Selected workspace observers removed")
    removed.expectedFulfillmentCount = 2
    removed.assertForOverFulfill = true
    let center = TestApplicationEventNotificationCenter(observerRemoved: { removed.fulfill() })
    let runtime = applicationRuntime(notificationCenter: center)
    let userInfo = [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current]

    center.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil, userInfo: userInfo)
    let stream = runtime.events(lifecycles: [.launched, .terminated])
    XCTAssertEqual(center.observerCount, 2, "Only requested kinds should register observers")
    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      center.post(name: lifecycle.notificationName, object: nil, userInfo: userInfo)
    }

    let events = await bufferedValues(
      from: stream, count: 2, description: "Launch and termination", removedObservers: [removed]
    )
    XCTAssertEqual(events.map(\.lifecycle), [.launched, .terminated])
    XCTAssertEqual(center.observerCount, 0)
  }

  func testSingleLifecycleStreamsIgnorePreviousAndIncompleteNotifications() async {
    let application = NSRunningApplication.current
    let snapshot = ApplicationSnapshot(runningApplication: application)
    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      let removed = expectation(description: "\(lifecycle.rawValue) observer removed")
      removed.assertForOverFulfill = true
      let center = TestApplicationEventNotificationCenter(observerRemoved: { removed.fulfill() })
      let runtime = applicationRuntime(notificationCenter: center)
      let userInfo = [NSWorkspace.applicationUserInfoKey: application]

      // A notification before subscription must not become fabricated stream history.
      center.post(name: lifecycle.notificationName, object: nil, userInfo: userInfo)
      let stream = runtime.events(lifecycles: [lifecycle])
      XCTAssertEqual(center.observerCount, 1, lifecycle.rawValue)
      center.post(name: lifecycle.notificationName, object: nil)
      center.post(
        name: lifecycle.notificationName, object: nil,
        userInfo: [NSWorkspace.applicationUserInfoKey: "Not a running application"])
      center.post(name: lifecycle.notificationName, object: nil, userInfo: userInfo)

      let events = await bufferedValues(
        from: stream, count: 1, description: lifecycle.rawValue, removedObservers: [removed]
      )
      XCTAssertEqual(events, [ApplicationEvent(lifecycle: lifecycle, application: snapshot)])
      XCTAssertEqual(center.observerCount, 0, lifecycle.rawValue)
    }
  }

  func testLifecycleStreamsRemoveObserversWhenCancelledBeforeConsumption() async {
    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      let removed = expectation(description: "\(lifecycle.rawValue) observer removed")
      removed.assertForOverFulfill = true
      let center = TestApplicationEventNotificationCenter(observerRemoved: { removed.fulfill() })
      let stream = applicationRuntime(notificationCenter: center).events(lifecycles: [lifecycle])
      XCTAssertEqual(center.observerCount, 1, lifecycle.rawValue)
      let finished = expectation(description: "\(lifecycle.rawValue) consumer stopped")
      var result: ApplicationEvent?
      let task = Task { @MainActor in
        defer { finished.fulfill() }
        for await event in stream {
          result = event
          return
        }
      }

      // Cancel before the consumer starts on the main actor.
      task.cancel()
      await fulfillment(of: [finished, removed], timeout: 1)
      XCTAssertNil(result, lifecycle.rawValue)
      XCTAssertEqual(center.observerCount, 0, lifecycle.rawValue)
    }
  }

  func testEmptyLifecycleStreamFinishesWithoutAddingObservers() async {
    let center = TestApplicationEventNotificationCenter()
    let runtime = applicationRuntime(notificationCenter: center)
    let stream = runtime.events(lifecycles: [])
    XCTAssertEqual(center.observerCount, 0)

    let result = await firstValueTask(from: stream).value
    XCTAssertNil(result)
  }

  private func bufferedValues(
    from stream: AsyncStream<ApplicationEvent>, count: Int, description: String,
    removedObservers: [XCTestExpectation] = []
  ) async -> [ApplicationEvent] {
    let received = expectation(description: "\(description) buffered values")
    received.expectedFulfillmentCount = count
    received.assertForOverFulfill = true
    let finished = expectation(description: "\(description) consumer stopped")
    let task = Task { @MainActor () -> [ApplicationEvent] in
      defer { finished.fulfill() }
      var values: [ApplicationEvent] = []
      for await value in stream {
        values.append(value)
        received.fulfill()
      }
      return values
    }

    await fulfillment(of: [received], timeout: 2)
    task.cancel()
    await fulfillment(of: [finished] + removedObservers, timeout: 2)
    return await task.value
  }
}
