import AppKit
import DesktopApplications
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationDuplicateActivationCoordinatorTests: XCTestCase {
  func testCoordinateTrimsNotificationName() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      notificationName: Notification.Name("  test.duplicate-process-activation-request\n"),
      runningProcessIdentifiers: [
        duplicateActivationCurrentProcessIdentifier, duplicateActivationProcessIdentifier,
      ],
      notificationCenter: notificationCenter
    )

    let result = coordinator.coordinate(onDuplicateActivationRequest: {})

    XCTAssertEqual(result, .duplicate)
    XCTAssertEqual(
      notificationCenter.posts,
      [
        .init(
          name: duplicateActivationNotificationName,
          object: duplicateActivationBundleIdentifier
        )
      ]
    )
  }

  func testCoordinateDerivesTheDefaultNotificationNameFromTheTrimmedIdentifier() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      bundleIdentifier: "  \(duplicateActivationBundleIdentifier)\n",
      notificationName: nil,
      runningProcessIdentifiers: [
        duplicateActivationCurrentProcessIdentifier, duplicateActivationProcessIdentifier,
      ],
      notificationCenter: notificationCenter
    )

    let result = coordinator.coordinate(onDuplicateActivationRequest: {})

    XCTAssertEqual(result, .duplicate)
    XCTAssertEqual(
      notificationCenter.posts,
      [
        duplicateActivationPost(
          name: Notification.Name("com.example.app.duplicate-process-activation-request.activate"))
      ]
    )
  }

  func testCoordinateWhenDuplicatePostsAndReturnsDuplicate() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [
        duplicateActivationCurrentProcessIdentifier, duplicateActivationProcessIdentifier,
      ],
      notificationCenter: notificationCenter
    )

    let result = coordinator.coordinate(onDuplicateActivationRequest: {})

    XCTAssertEqual(result, .duplicate)
    XCTAssertEqual(notificationCenter.posts, [duplicateActivationPost()])
  }

  func testCoordinateIgnoresInvalidProcessIdentifiers() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [0, -1, duplicateActivationCurrentProcessIdentifier],
      notificationCenter: notificationCenter
    )

    let result = coordinator.coordinate(onDuplicateActivationRequest: {})

    XCTAssertEqual(result, .unique)
    XCTAssertTrue(notificationCenter.posts.isEmpty)
  }

  func testCoordinateWithInvalidCurrentProcessIdentifierDetectsDuplicate()
    throws
  {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      currentProcessIdentifier: 0,
      runningProcessIdentifiers: [duplicateActivationProcessIdentifier],
      notificationCenter: notificationCenter
    )

    let result = coordinator.coordinate(onDuplicateActivationRequest: {})

    XCTAssertEqual(result, .duplicate)
    XCTAssertEqual(notificationCenter.posts, [duplicateActivationPost()])
  }

  func testCoordinateWithInvalidCurrentProcessIdentifierIgnoresInvalidCandidates()
    throws
  {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      currentProcessIdentifier: 0,
      runningProcessIdentifiers: [0, -1],
      notificationCenter: notificationCenter
    )

    let result = coordinator.coordinate(onDuplicateActivationRequest: {})

    XCTAssertEqual(result, .unique)
    XCTAssertTrue(notificationCenter.posts.isEmpty)
  }

  func testCoordinateWhenUniqueRegistersObserverAndCallbackRuns() async throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let expectation = expectation(
      description: "duplicate-process activation request callback runs"
    )
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [duplicateActivationCurrentProcessIdentifier],
      notificationCenter: notificationCenter
    )

    let result = coordinator.coordinate {
      expectation.fulfill()
    }
    XCTAssertEqual(result, .unique)
    let registration = try XCTUnwrap(notificationCenter.observerRegistrations.values.first)
    XCTAssertEqual(registration.name, duplicateActivationNotificationName)
    XCTAssertEqual(registration.object, duplicateActivationBundleIdentifier)
    XCTAssertTrue(registration.queue === OperationQueue.main)

    notificationCenter.trigger(
      name: duplicateActivationNotificationName,
      bundleIdentifier: duplicateActivationBundleIdentifier)
    await fulfillment(of: [expectation], timeout: 1.0)
  }

  func testCoordinateActivatingCurrentApplicationRegistersActivationCallback() async throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let expectation = expectation(description: "current application is activated")
    var activationOptions: [NSApplication.ActivationOptions] = []
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [duplicateActivationCurrentProcessIdentifier],
      notificationCenter: notificationCenter,
      activateCurrentApplication: { options in
        activationOptions.append(options)
        expectation.fulfill()
        return true
      }
    )

    let result = coordinator.coordinateActivatingCurrentApplication(options: [.activateAllWindows])
    XCTAssertEqual(result, .unique)

    notificationCenter.trigger(
      name: duplicateActivationNotificationName,
      bundleIdentifier: duplicateActivationBundleIdentifier)
    await fulfillment(of: [expectation], timeout: 1.0)

    XCTAssertEqual(activationOptions, [.activateAllWindows])
  }

  func testCoordinateActivatingCurrentApplicationDoesNotActivateDuplicateProcess() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    var activationRequestCount = 0
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [
        duplicateActivationCurrentProcessIdentifier, duplicateActivationProcessIdentifier,
      ],
      notificationCenter: notificationCenter,
      activateCurrentApplication: { _ in
        activationRequestCount += 1
        return true
      }
    )

    let result = coordinator.coordinateActivatingCurrentApplication()

    XCTAssertEqual(result, .duplicate)
    XCTAssertEqual(activationRequestCount, 0)
    XCTAssertEqual(notificationCenter.posts, [duplicateActivationPost()])
  }

  func testCoordinateActivatingCurrentApplicationDoesNotRetainCoordinator() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    weak var weakCoordinator: ApplicationDuplicateActivationCoordinator?

    do {
      let coordinator = try makeDuplicateActivationCoordinator(
        runningProcessIdentifiers: [duplicateActivationCurrentProcessIdentifier],
        notificationCenter: notificationCenter
      )
      weakCoordinator = coordinator

      XCTAssertEqual(coordinator.coordinateActivatingCurrentApplication(), .unique)
    }

    XCTAssertNil(weakCoordinator)
    XCTAssertEqual(notificationCenter.removedObservers.count, 1)
  }

  func testStopRemovesObserver() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [],
      notificationCenter: notificationCenter
    )

    _ = coordinator.coordinate(onDuplicateActivationRequest: {})
    let observer = try XCTUnwrap(notificationCenter.observerRegistrations.keys.first)
    coordinator.stop()

    XCTAssertEqual(notificationCenter.removedObservers, [observer])
    XCTAssertTrue(notificationCenter.observerRegistrations.isEmpty)
  }

  func testStopPreventsFutureActivationRequests() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [],
      notificationCenter: notificationCenter
    )

    _ = coordinator.coordinate { XCTFail("Stopped observer received a notification") }
    coordinator.stop()

    let delivered = notificationCenter.trigger(
      name: duplicateActivationNotificationName,
      bundleIdentifier: duplicateActivationBundleIdentifier)

    XCTAssertEqual(delivered, 0)
    XCTAssertEqual(notificationCenter.removedObservers.count, 1)
  }

  func testRepeatedCoordinateReplacesObserver() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [],
      notificationCenter: notificationCenter
    )

    XCTAssertEqual(coordinator.coordinate(onDuplicateActivationRequest: {}), .unique)
    XCTAssertEqual(coordinator.coordinate(onDuplicateActivationRequest: {}), .unique)

    XCTAssertEqual(notificationCenter.removedObservers.count, 1)
  }

  func testRepeatedCoordinateDoesNotRunReplacedObserver() async throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [],
      notificationCenter: notificationCenter
    )

    let replacement = expectation(description: "Replacement observer receives the notification")
    XCTAssertEqual(
      coordinator.coordinate { XCTFail("Replaced observer received a notification") }, .unique)
    XCTAssertEqual(coordinator.coordinate { replacement.fulfill() }, .unique)

    let delivered = notificationCenter.trigger(
      name: duplicateActivationNotificationName,
      bundleIdentifier: duplicateActivationBundleIdentifier)

    XCTAssertEqual(delivered, 1)
    await fulfillment(of: [replacement], timeout: 1.0)
    XCTAssertEqual(notificationCenter.removedObservers.count, 1)
  }

  func testDuplicateCoordinateRemovesExistingObserver() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let runningProcessIdentifiers = FakeRunningProcessIdentifiers([
      duplicateActivationCurrentProcessIdentifier
    ])
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: { _ in runningProcessIdentifiers.identifiers },
      notificationCenter: notificationCenter
    )

    XCTAssertEqual(coordinator.coordinate(onDuplicateActivationRequest: {}), .unique)

    runningProcessIdentifiers.identifiers = [
      duplicateActivationCurrentProcessIdentifier,
      duplicateActivationProcessIdentifier,
    ]
    XCTAssertEqual(coordinator.coordinate(onDuplicateActivationRequest: {}), .duplicate)

    XCTAssertEqual(notificationCenter.removedObservers.count, 1)
    XCTAssertEqual(notificationCenter.posts, [duplicateActivationPost()])
  }

  func testStopIsIdempotentWithoutObserver() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [],
      notificationCenter: notificationCenter
    )

    coordinator.stop()
    coordinator.stop()

    XCTAssertTrue(notificationCenter.removedObservers.isEmpty)
  }

  func testObserverIgnoresDifferentBundleIdentifier() throws {
    let notificationCenter = FakeDuplicateActivationNotificationCenter()
    let coordinator = try makeDuplicateActivationCoordinator(
      runningProcessIdentifiers: [duplicateActivationCurrentProcessIdentifier],
      notificationCenter: notificationCenter
    )

    let result = coordinator.coordinate { XCTFail("Observer received another app’s notification") }
    XCTAssertEqual(result, .unique)

    let delivered = notificationCenter.trigger(
      name: duplicateActivationNotificationName, bundleIdentifier: "com.example.other")

    XCTAssertEqual(delivered, 0)
  }
}
