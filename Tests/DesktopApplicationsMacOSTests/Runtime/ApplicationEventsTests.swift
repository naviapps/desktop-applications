import AppKit
import DesktopApplications
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationEventsTests: XCTestCase {
  func testApplicationEventsYieldsLifecycleAndApplication() async {
    let eventSource = TestApplicationEventSource()
    let application = applicationRuntimeEventSnapshot()
    let runtime = applicationRuntime(eventSource: eventSource)
    let stream = runtime.events()
    let task = Task { () -> [ApplicationEvent] in
      var values: [ApplicationEvent] = []
      for await value in stream {
        values.append(value)
        if values.count == ApplicationEvent.Lifecycle.allCases.count {
          return values
        }
      }
      return values
    }

    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      eventSource.emit(lifecycle, snapshot: application)
    }

    let results = await task.value
    XCTAssertEqual(
      results.map(\.lifecycle), ApplicationEvent.Lifecycle.allCases)
    for result in results {
      XCTAssertEqual(result.application, application)
    }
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

  func testApplicationEventsIgnoreEventsWithoutApplicationSnapshot() async {
    let eventSource = TestApplicationEventSource()
    let application = applicationRuntimeEventSnapshot()
    let runtime = applicationRuntime(eventSource: eventSource)
    let task = firstValueTask(from: runtime.events())

    eventSource.emit(.launched, snapshot: nil)
    eventSource.emit(.launched, snapshot: application)

    let result = await task.value
    XCTAssertEqual(result?.lifecycle, .launched)
    XCTAssertEqual(result?.application, application)
  }

  func testApplicationManagerSnapshotStreamsBufferImmediateEventsWithoutReplayingHistory() async {
    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      let eventSource = TestApplicationEventSource()
      let runtime = applicationRuntime(eventSource: eventSource)
      let historical = applicationRuntimeEventSnapshot(processIdentifier: 100)
      let first = applicationRuntimeEventSnapshot(processIdentifier: 101)
      let second = applicationRuntimeEventSnapshot(processIdentifier: 102)
      eventSource.emit(lifecycle, snapshot: historical)
      let stream = lifecycle.applicationSnapshots(from: runtime)

      // All emissions precede the first suspension, including forwarding-task startup.
      eventSource.emit(lifecycle.otherLifecycle, snapshot: historical)
      eventSource.emit(lifecycle, snapshot: first)
      eventSource.emit(lifecycle, snapshot: second)

      let snapshots = await bufferedValues(from: stream, count: 2, description: lifecycle.rawValue)
      XCTAssertEqual(snapshots, [first, second], lifecycle.rawValue)
    }
  }

  func testWorkspaceSnapshotStreamsRegisterImmediatelyAndRemoveObserversAfterCancellation() async {
    let application = NSRunningApplication.current
    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      let removed = expectation(description: "\(lifecycle.rawValue) observer removed")
      removed.assertForOverFulfill = true
      let center = TestApplicationEventNotificationCenter(observerRemoved: { removed.fulfill() })
      let runtime = applicationRuntime(notificationCenter: center)
      let userInfo = [NSWorkspace.applicationUserInfoKey: application]

      // A notification before subscription must not become fabricated stream history.
      center.post(name: lifecycle.notificationName, object: nil, userInfo: userInfo)
      let stream = lifecycle.applicationSnapshots(from: runtime)
      XCTAssertEqual(center.observerCount, 1, lifecycle.rawValue)
      center.post(name: lifecycle.notificationName, object: nil, userInfo: userInfo)

      let snapshots = await bufferedValues(
        from: stream, count: 1, description: lifecycle.rawValue, removedObservers: [removed]
      )
      XCTAssertEqual(snapshots.count, 1, lifecycle.rawValue)
      XCTAssertEqual(center.observerCount, 0, lifecycle.rawValue)
    }
  }

  func testWorkspaceSnapshotStreamsRemoveObserversWhenCancelledBeforeConsumption() async {
    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      let removed = expectation(description: "\(lifecycle.rawValue) observer removed")
      removed.assertForOverFulfill = true
      let center = TestApplicationEventNotificationCenter(observerRemoved: { removed.fulfill() })
      let stream = lifecycle.applicationSnapshots(
        from: applicationRuntime(notificationCenter: center))
      XCTAssertEqual(center.observerCount, 1, lifecycle.rawValue)
      let finished = expectation(description: "\(lifecycle.rawValue) consumer stopped")
      var result: ApplicationSnapshot?
      let task = Task { @MainActor in
        defer { finished.fulfill() }
        for await snapshot in stream {
          result = snapshot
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

  func testApplicationManagerSnapshotStreamsIgnoreOtherLifecycleEvents() async {
    let application = applicationRuntimeEventSnapshot()

    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      let eventSource = TestApplicationEventSource()
      let runtime = applicationRuntime(eventSource: eventSource)
      let task = firstValueTask(from: lifecycle.applicationSnapshots(from: runtime))

      eventSource.emit(lifecycle.otherLifecycle, snapshot: application)

      XCTAssertFalse(task.isCancelled, lifecycle.rawValue)
      task.cancel()
      let result = await task.value
      XCTAssertNil(result, lifecycle.rawValue)
    }
  }

  func testApplicationManagerSnapshotStreamsIgnoreEventsWithoutApplicationSnapshot()
    async
  {
    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      let eventSource = TestApplicationEventSource()
      let runtime = applicationRuntime(eventSource: eventSource)
      let task = firstValueTask(from: lifecycle.applicationSnapshots(from: runtime))

      eventSource.emit(lifecycle, snapshot: nil)

      XCTAssertFalse(task.isCancelled, lifecycle.rawValue)
      task.cancel()
      let result = await task.value
      XCTAssertNil(result, lifecycle.rawValue)
    }
  }

  func testApplicationManagerSnapshotStreamsStopAfterCancellation() async {
    let application = applicationRuntimeEventSnapshot()

    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      let eventSource = TestApplicationEventSource()
      let runtime = applicationRuntime(eventSource: eventSource)
      let task = firstValueTask(from: lifecycle.applicationSnapshots(from: runtime))

      task.cancel()
      let result = await task.value
      XCTAssertNil(result, lifecycle.rawValue)

      eventSource.emit(lifecycle, snapshot: application)
    }
  }

  func testApplicationEventsStopsAfterCancellation() async {
    let eventSource = TestApplicationEventSource()
    let application = applicationRuntimeEventSnapshot()
    let runtime = applicationRuntime(eventSource: eventSource)
    let task = firstValueTask(from: runtime.events())

    task.cancel()
    let result = await task.value
    XCTAssertNil(result)

    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      eventSource.emit(lifecycle, snapshot: application)
    }
  }

  func testApplicationEventSourceFinishesEmptyLifecycleStreams() async {
    let eventSource = TestApplicationEventSource()
    let task = firstValueTask(from: eventSource.eventStream(lifecycles: []))

    let result = await task.value
    XCTAssertNil(result)
  }

  func testWorkspaceApplicationEventSourceFinishesEmptyLifecycleStreams()
    async
  {
    let eventSource = WorkspaceApplicationEventSource(workspace: .shared)
    let task = firstValueTask(from: eventSource.eventStream(lifecycles: []))

    let result = await task.value
    XCTAssertNil(result)
  }

  private func bufferedValues<Value: Sendable>(
    from stream: AsyncStream<Value>, count: Int, description: String,
    removedObservers: [XCTestExpectation] = []
  ) async -> [Value] {
    let received = expectation(description: "\(description) buffered values")
    received.expectedFulfillmentCount = count
    received.assertForOverFulfill = true
    let finished = expectation(description: "\(description) consumer stopped")
    let task = Task { @MainActor () -> [Value] in
      defer { finished.fulfill() }
      var values: [Value] = []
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
