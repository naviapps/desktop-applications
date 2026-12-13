import AppKit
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
    let changes = ApplicationManager.runningApplicationChanges(
      in: workspace, membership: \.applications, policy: \.policy)
    let consumer = Task { @MainActor in
      for await _ in changes {
        let application = workspace.applications.first
        policies.append(application?.policy)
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

    workspace.applications = [app]
    await fulfillment(of: [added], timeout: 2)
    app.policy = .regular
    await fulfillment(of: [promoted], timeout: 2)
    app.policy = .accessory
    await fulfillment(of: [demoted], timeout: 2)
    workspace.applications = []
    await fulfillment(of: [removed], timeout: 2)
    consumer.cancel()
    await consumer.value
    XCTAssertEqual(policies, [.accessory, .regular, .accessory, nil])
  }

  func testCancellationReleasesTheObservedWorkspace() async {
    var workspace: WorkspaceFixture? = WorkspaceFixture()
    weak let observedWorkspace = workspace
    let subscribed = expectation(description: "Workspace stream yielded its first change")
    let changes = ApplicationManager.runningApplicationChanges(
      in: workspace!, membership: \.applications, policy: \.policy)
    let consumer = Task { @MainActor in
      for await _ in changes { subscribed.fulfill() }
    }
    workspace?.applications = [RunningApplicationFixture()]
    await fulfillment(of: [subscribed], timeout: 2)
    workspace = nil
    consumer.cancel()
    await consumer.value
    for _ in 0..<20 where observedWorkspace != nil { await Task.yield() }
    XCTAssertNil(observedWorkspace)
  }
}

private final class WorkspaceFixture: NSObject {
  @objc dynamic var applications: [RunningApplicationFixture] = []
}

private final class RunningApplicationFixture: NSObject {
  @objc dynamic var policy: NSApplication.ActivationPolicy = .accessory
}
