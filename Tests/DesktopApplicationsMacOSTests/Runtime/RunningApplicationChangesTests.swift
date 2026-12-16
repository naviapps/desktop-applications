import AppKit
import CDesktopApplications
import Synchronization
import XCTest

@MainActor
final class RunningApplicationChangesTests: XCTestCase {
  func testMembershipAndPolicyChangesOfTheSameRunningApplication() async throws {
    let workspace = WorkspaceFixture()
    let app = RunningApplicationFixture()
    let observation = RunningChangesProbe()
    let token = try XCTUnwrap(observation.observe(workspace))
    defer { desktop_applications_macos_cancel_running_changes(token) }
    XCTAssertEqual(observation.callbackThreads, [])

    workspace.setRunningApplications([app])
    XCTAssertEqual(observation.callbackThreads, [true])
    XCTAssertEqual(regularLabels(token), [])

    await Task.detached { app.setPolicy(.regular) }.value
    XCTAssertEqual(observation.callbackThreads, [true, false])
    XCTAssertEqual(
      regularLabels(token),
      [ApplicationLabel(bundleIdentifier: "com.example.fixture", name: "Fixture 日本語")])

    app.setPolicy(.accessory)
    XCTAssertEqual(observation.callbackThreads, [true, false, true])
    XCTAssertEqual(regularLabels(token), [])

    workspace.setRunningApplications([])
    XCTAssertEqual(observation.callbackThreads, [true, false, true, true])
    XCTAssertEqual(regularLabels(token), [])
    app.setPolicy(.regular)
    XCTAssertEqual(observation.callbackThreads, [true, false, true, true])
  }

  func testCancellationReleasesTheObservedWorkspace() async throws {
    var workspace: WorkspaceFixture? = WorkspaceFixture()
    let app = RunningApplicationFixture(name: "")
    workspace?.setRunningApplications([app])
    weak let observedWorkspace = workspace
    let observation = RunningChangesProbe()
    let token = try XCTUnwrap(observation.observe(try XCTUnwrap(workspace)))
    XCTAssertEqual(observation.callbackThreads, [])

    workspace = nil
    XCTAssertNotNil(observedWorkspace)
    app.setPolicy(.regular)
    XCTAssertEqual(observation.callbackThreads, [true])
    XCTAssertEqual(
      regularLabels(token), [ApplicationLabel(bundleIdentifier: "com.example.fixture", name: "")])

    desktop_applications_macos_cancel_running_changes(token)
    app.setPolicy(.accessory)
    XCTAssertEqual(observation.callbackThreads, [true])
    for _ in 0..<20 {
      if observedWorkspace == nil && observation.destructionCount == 1 { break }
      await Task.yield()
    }
    XCTAssertNil(observedWorkspace)
    XCTAssertEqual(observation.destructionCount, 1)
  }
}

private struct ApplicationLabel: Equatable {
  let bundleIdentifier: String
  let name: String
}

@MainActor
private func regularLabels(_ token: OpaquePointer) -> [ApplicationLabel] {
  var labels: [ApplicationLabel] = []
  withUnsafeMutablePointer(to: &labels) { output in
    desktop_applications_macos_visit_regular_application_labels(nil, token, output) {
      context, identifier, name in
      guard let context, let identifierData = identifier.data, let nameData = name.data else {
        return
      }
      context.assumingMemoryBound(to: [ApplicationLabel].self).pointee.append(
        ApplicationLabel(
          bundleIdentifier: String(
            decoding: UnsafeBufferPointer(start: identifierData, count: identifier.length),
            as: UTF8.self),
          name: String(
            decoding: UnsafeBufferPointer(start: nameData, count: name.length), as: UTF8.self)))
    }
  }
  return labels
}

private final class RunningChangesProbe: Sendable {
  private let threads = Mutex([Bool]())
  private let destructions = Mutex(0)

  var callbackThreads: [Bool] { threads.withLock { $0 } }
  var destructionCount: Int { destructions.withLock { $0 } }

  @MainActor
  func observe(_ workspace: WorkspaceFixture) -> OpaquePointer? {
    let context = Unmanaged.passRetained(self).toOpaque()
    return withExtendedLifetime(workspace) {
      desktop_applications_macos_observe_running_changes(
        UnsafeRawPointer(Unmanaged.passUnretained(workspace).toOpaque()),
        recordRunningChange, context, destroyRunningChangesProbe)
    }
  }

  func record() {
    threads.withLock { $0.append(Thread.isMainThread) }
  }

  func destroy() {
    destructions.withLock { $0 += 1 }
  }
}

private func recordRunningChange(_ context: UnsafeMutableRawPointer?) {
  guard let context else { return }
  Unmanaged<RunningChangesProbe>.fromOpaque(context).takeUnretainedValue().record()
}

private func destroyRunningChangesProbe(_ context: UnsafeMutableRawPointer?) {
  guard let context else { return }
  Unmanaged<RunningChangesProbe>.fromOpaque(context).takeRetainedValue().destroy()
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
  private let name: String

  init(name: String = "Fixture 日本語") {
    self.name = name
    super.init()
  }

  override var processIdentifier: pid_t { 707 }
  override var activationPolicy: NSApplication.ActivationPolicy { policy.withLock { $0 } }
  override var isTerminated: Bool { false }
  override var bundleIdentifier: String? { "com.example.fixture" }
  override var localizedName: String? { name }

  func setPolicy(_ newValue: NSApplication.ActivationPolicy) {
    willChangeValue(forKey: "activationPolicy")
    policy.withLock { $0 = newValue }
    didChangeValue(forKey: "activationPolicy")
  }
}
