import AppKit
import CDesktopApplications
import DesktopApplications
import Foundation
import Synchronization

private struct PolicyReceipt: Decodable {
  let processId: pid_t
  let activationPolicy: Int
  let requestedPolicy: Int
  let policyRequestAccepted: Bool

  static func read(_ url: URL) -> Self? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }
}

private struct LabelLookup {
  let identifier: String
  var found = false
}

private final class PolicyInvalidationSignal: Sendable {
  let continuation: AsyncStream<Void>.Continuation

  init(_ continuation: AsyncStream<Void>.Continuation) {
    self.continuation = continuation
  }
}

private func yieldPolicyInvalidation(_ context: UnsafeMutableRawPointer?) {
  guard let context else { return }
  let signal = Unmanaged<PolicyInvalidationSignal>.fromOpaque(context).takeUnretainedValue()
  signal.continuation.yield(())
}

private func releasePolicyInvalidationSignal(_ context: UnsafeMutableRawPointer?) {
  guard let context else { return }
  Unmanaged<PolicyInvalidationSignal>.fromOpaque(context).release()
}

@MainActor
func acceptRunningApplicationChanges(
  owned: NSRunningApplication, snapshot: ApplicationSnapshot, command: URL, receipt: URL
) async throws {
  guard let identifier = snapshot.bundleIdentifier else {
    throw AcceptanceError.failed("The owned Target snapshot has no bundle identifier")
  }
  let workspace = NSWorkspace.shared
  let workspacePointer = UnsafeRawPointer(Unmanaged.passUnretained(workspace).toOpaque())

  func nativePolicy() -> NSApplication.ActivationPolicy? {
    let matches = workspace.runningApplications.filter { $0.bundleIdentifier == identifier }
    guard matches.count == 1, let match = matches.first,
      match == owned, match.processIdentifier == snapshot.processIdentifier, !match.isTerminated
    else { return nil }
    return match.activationPolicy
  }

  func isListed(changes: OpaquePointer? = nil) -> Bool {
    var lookup = LabelLookup(identifier: identifier)
    withUnsafeMutablePointer(to: &lookup) { output in
      desktop_applications_macos_visit_regular_application_labels(
        changes == nil ? workspacePointer : nil, changes, output
      ) { context, identifier, _ in
        guard let context, let data = identifier.data else { return }
        let lookup = context.assumingMemoryBound(to: LabelLookup.self)
        let bytes = UnsafeBufferPointer(start: data, count: identifier.length)
        if lookup.pointee.identifier.utf8.elementsEqual(bytes) {
          lookup.pointee.found = true
        }
      }
    }
    return lookup.found
  }

  let baseline = PolicyReceipt.read(receipt)
  try require(
    baseline?.processId == snapshot.processIdentifier
      && baseline?.activationPolicy == NSApplication.ActivationPolicy.regular.rawValue,
    "Expected a regular Target baseline receipt for the owned PID")
  try await wait(timeout: .seconds(5), message: "AppKit did not see the regular Target") {
    nativePolicy() == .regular
  }
  try require(
    isListed(), "The native label query did not list the regular Target before subscribing")

  let membershipChanges = Mutex(0)
  let membership = workspace.observe(\.runningApplications) { @Sendable _, _ in
    membershipChanges.withLock { $0 += 1 }
  }
  defer { membership.invalidate() }
  var changes: [(policy: NSApplication.ActivationPolicy?, listed: Bool)] = []
  let (invalidations, invalidate) = AsyncStream<Void>.makeStream(
    bufferingPolicy: .bufferingNewest(1))
  let context = Unmanaged.passRetained(PolicyInvalidationSignal(invalidate)).toOpaque()
  guard
    let token = desktop_applications_macos_observe_running_changes(
      workspacePointer, yieldPolicyInvalidation, context, releasePolicyInvalidationSignal)
  else {
    throw AcceptanceError.failed("The native observer did not subscribe to running applications")
  }
  let observation = Task { @MainActor in
    for await _ in invalidations {
      guard !Task.isCancelled else { return }
      changes.append((nativePolicy(), isListed(changes: token)))
    }
  }
  defer {
    observation.cancel()
    desktop_applications_macos_cancel_running_changes(token)
  }
  try require(isListed(changes: token), "The subscribed workspace did not list the regular Target")

  func requireStableMembership() throws {
    try require(
      membershipChanges.withLock { $0 } == 0,
      "Workspace membership notified during the isolated policy probe")
  }

  // No owned launch or termination may be in flight when the probe begins.
  try await Task.sleep(for: .milliseconds(500))
  try requireStableMembership()
  try require(
    changes.isEmpty, "Received a running-app invalidation before requesting a policy change")

  for policy in [NSApplication.ActivationPolicy.accessory, .regular] {
    let eventCount = changes.count
    try Data(String(policy.rawValue).utf8).write(to: command, options: .atomic)
    var result: PolicyReceipt?
    try await wait(timeout: .seconds(5), message: "Target did not acknowledge policy \(policy)") {
      result = PolicyReceipt.read(receipt)
      return result?.requestedPolicy == policy.rawValue
    }
    try require(
      result?.processId == snapshot.processIdentifier && result?.policyRequestAccepted == true,
      "The owned PID did not accept policy \(policy)")
    try await wait(
      timeout: .seconds(5), message: "No invalidation reflected the same PID at policy \(policy)"
    ) {
      changes.dropFirst(eventCount).contains {
        $0.policy == policy && $0.listed == (policy == .regular)
      }
    }
    try requireStableMembership()
  }
  print("Native macOS running application invalidation on same-PID policy changes passed.")
}
