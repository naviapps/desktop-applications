import AppKit
import Synchronization
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class RunningApplicationChangesTests: XCTestCase {
  func testMembershipAndPolicyChangesOfTheSameRunningApplication() async {
    let workspace = WorkspaceFixture()
    let app = RunningApplicationFixture()
    let added = expectation(description: "New accessory application was observed")
    let promoted = expectation(description: "The running application became regular")
    let demoted = expectation(description: "The same application returned to accessory")
    let removed = expectation(description: "Application was removed from the workspace")
    var policies: [NSApplication.ActivationPolicy?] = []
    let changes = ApplicationManager(workspace: workspace).runningApplicationChanges()
    let consumer = Task { @MainActor in
      for await _ in changes {
        let application = workspace.runningApplications.first
        policies.append(application?.activationPolicy)
        if let application { XCTAssertTrue(application === app) }
        switch policies {
        case [.accessory]: added.fulfill()
        case [.accessory, .regular]: promoted.fulfill()
        case [.accessory, .regular, .accessory]: demoted.fulfill()
        case [.accessory, .regular, .accessory, nil]: removed.fulfill()
        default: XCTFail("Unexpected application change sequence")
        }
      }
    }
    defer { consumer.cancel() }

    workspace.setRunningApplications([app])
    await fulfillment(of: [added], timeout: 2)
    await Task.detached { app.setPolicy(.regular) }.value
    await fulfillment(of: [promoted], timeout: 2)
    app.setPolicy(.accessory)
    await fulfillment(of: [demoted], timeout: 2)
    workspace.setRunningApplications([])
    await fulfillment(of: [removed], timeout: 2)
    consumer.cancel()
    await consumer.value
    XCTAssertEqual(policies, [.accessory, .regular, .accessory, nil])
  }

  func testCancellationReleasesTheObservedWorkspace() async {
    var workspace: WorkspaceFixture? = WorkspaceFixture()
    weak let observedWorkspace = workspace
    let subscribed = expectation(description: "Workspace stream yielded its first change")
    let changes = ApplicationManager(workspace: workspace!).runningApplicationChanges()
    let consumer = Task { @MainActor in
      for await _ in changes { subscribed.fulfill() }
    }
    workspace?.setRunningApplications([RunningApplicationFixture()])
    await fulfillment(of: [subscribed], timeout: 2)
    workspace = nil
    consumer.cancel()
    await consumer.value
    for _ in 0..<20 where observedWorkspace != nil { await Task.yield() }
    XCTAssertNil(observedWorkspace)
  }
}

private final class WorkspaceFixture: NSWorkspace, @unchecked Sendable {
  private let applications = Mutex([NSRunningApplication]())

  override var runningApplications: [NSRunningApplication] { applications.withLock { $0 } }

  func setRunningApplications(_ newValue: [NSRunningApplication]) {
    willChangeValue(forKey: "runningApplications")
    applications.withLock { $0 = newValue }
    didChangeValue(forKey: "runningApplications")
  }
}

private final class RunningApplicationFixture: NSRunningApplication, @unchecked Sendable {
  private let policy = Mutex(NSApplication.ActivationPolicy.accessory)

  override var activationPolicy: NSApplication.ActivationPolicy { policy.withLock { $0 } }

  func setPolicy(_ newValue: NSApplication.ActivationPolicy) {
    willChangeValue(forKey: "activationPolicy")
    policy.withLock { $0 = newValue }
    didChangeValue(forKey: "activationPolicy")
  }
}
