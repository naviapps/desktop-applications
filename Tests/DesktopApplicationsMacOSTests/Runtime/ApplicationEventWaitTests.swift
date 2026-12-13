import AppKit
import DesktopApplications
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationEventWaitTests: XCTestCase {
  // Tests that emit before the asynchronous waiter subscribes explicitly opt in to buffered input.
  // Live notification timing is covered separately by ApplicationEventsTests.
  func testWaitForApplicationEventReturnsNilOnTimeout() async {
    let eventSource = TestApplicationEventSource()
    let runtime = applicationRuntime(eventSource: eventSource)
    let result = await runtime.waitForApplicationEvent(
      .activated,
      bundleIdentifier: Self.missingBundleIdentifier,
      timeout: Self.shortTimeout
    )

    XCTAssertNil(result)
  }

  func testExpiredAndAlreadyCancelledEventWaitsSkipSubscription() async {
    let runtime = ApplicationManager(
      dependencies: ApplicationManagerDependencies(eventSource: { _ in
        XCTFail("An expired or cancelled wait should not subscribe")
        return InertApplicationEventSource()
      }))
    for timeout in [Duration.zero, .milliseconds(-1)] {
      let result = await runtime.waitForApplicationEvent(
        .activated, bundleIdentifier: "com.example.event", timeout: timeout)
      XCTAssertNil(result)
    }

    let task = applicationRuntimeEventWaitTask(
      runtime: runtime, lifecycle: .activated, bundleIdentifier: "com.example.event",
      timeout: Self.longTimeout)
    task.cancel()
    let result = await task.value
    XCTAssertNil(result)
  }

  func testEventDeadlineIncludesObserverSetup() async {
    let source = TestApplicationEventSource(replaysPastEvents: true)
    let application = applicationRuntimeEventSnapshot()
    let runtime = ApplicationManager(
      dependencies: ApplicationManagerDependencies(eventSource: { _ in
        Thread.sleep(forTimeInterval: 0.2)
        source.emit(.activated, snapshot: application)
        return source
      }))

    let result = await runtime.waitForApplicationEvent(
      .activated, bundleIdentifier: "com.example.event", timeout: .milliseconds(100))

    XCTAssertNil(result)
  }

  func testVeryLongEventWaitRemainsCancellable() async throws {
    let source = TestApplicationEventSource()
    let subscribed = expectation(description: "Long wait selected its observer")
    let runtime = ApplicationManager(
      dependencies: ApplicationManagerDependencies(eventSource: { _ in
        subscribed.fulfill()
        return source
      }))
    let task = applicationRuntimeEventWaitTask(
      runtime: runtime, lifecycle: .activated, bundleIdentifier: "com.example.event",
      timeout: .seconds(Int64.max))
    defer { task.cancel() }
    await fulfillment(of: [subscribed], timeout: 2)
    try await Task.sleep(for: .milliseconds(25))
    task.cancel()
    let result = await task.value
    XCTAssertNil(result)
  }

  func testWaitForApplicationEventReturnsTheMatchingBufferedEvent() async {
    let eventSource = TestApplicationEventSource(replaysPastEvents: true)
    let bundleIdentifier = "com.example.event"
    let application = applicationRuntimeEventSnapshot(bundleIdentifier: bundleIdentifier)
    let unrelated = applicationRuntimeEventSnapshot(bundleIdentifier: Self.missingBundleIdentifier)
    eventSource.emit(.launched, snapshot: application)
    eventSource.emit(.activated, snapshot: unrelated)
    eventSource.emit(.activated, snapshot: application)

    let result = await applicationRuntime(eventSource: eventSource).waitForApplicationEvent(
      .activated, bundleIdentifier: " \(bundleIdentifier)\n", timeout: Self.longTimeout
    )

    XCTAssertEqual(result, ApplicationEvent(lifecycle: .activated, application: application))
  }

  func testWaitForApplicationEventPreservesCanonicalBundleMatching() async {
    let source = TestApplicationEventSource(replaysPastEvents: true)
    let application = applicationRuntimeEventSnapshot(
      bundleIdentifier: "com.example.cafe\u{0301}", isTerminated: true)
    let padded = applicationRuntimeEventSnapshot(
      bundleIdentifier: " com.example.cafe\u{0301} ", isTerminated: true)
    source.emit(.terminated, snapshot: padded)
    source.emit(.terminated, snapshot: application)

    let result = await applicationRuntime(eventSource: source).waitForApplicationEvent(
      .terminated, bundleIdentifier: " com.example.café ", timeout: Self.longTimeout)

    XCTAssertEqual(result, ApplicationEvent(lifecycle: .terminated, application: application))
  }

  func testWaitForApplicationEventReturnsNilForBlankBundleIdentifier() async {
    let eventSource = TestApplicationEventSource()
    let runtime = applicationRuntime(eventSource: eventSource)
    let result = await runtime.waitForApplicationEvent(
      .activated,
      bundleIdentifier: "   ",
      timeout: Self.longTimeout
    )

    XCTAssertNil(result)
  }

  func testWaitForApplicationEventMatchesAllLifecycleKinds() async {
    let application = applicationRuntimeEventSnapshot()
    let bundleIdentifier = application.bundleIdentifier!

    for lifecycle in ApplicationEvent.Lifecycle.allCases {
      let eventSource = TestApplicationEventSource(replaysPastEvents: true)
      let runtime = applicationRuntime(eventSource: eventSource)
      eventSource.emit(lifecycle.otherLifecycle, snapshot: application)
      eventSource.emit(lifecycle, snapshot: application)

      let result = await runtime.waitForApplicationEvent(
        lifecycle,
        bundleIdentifier: bundleIdentifier,
        timeout: Self.longTimeout
      )
      XCTAssertEqual(result, ApplicationEvent(lifecycle: lifecycle, application: application))
    }
  }

  private static let missingBundleIdentifier = "com.example.missing.app"
  private static let shortTimeout = Duration.milliseconds(50)
  private static let longTimeout = Duration.seconds(1)
}
