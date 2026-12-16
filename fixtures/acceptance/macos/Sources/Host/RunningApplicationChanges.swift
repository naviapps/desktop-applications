import AppKit
import DesktopApplications
import DesktopApplicationsMacOS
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

@MainActor
func acceptRunningApplicationChanges(
  manager: ApplicationManager, owned: NSRunningApplication, snapshot: ApplicationSnapshot,
  command: URL, receipt: URL
) async throws {
  let workspace = NSWorkspace.shared

  func nativePolicy() -> NSApplication.ActivationPolicy? {
    let matches = workspace.runningApplications.filter {
      $0.bundleIdentifier == snapshot.bundleIdentifier
    }
    guard matches.count == 1, let match = matches.first,
      match == owned, match.processIdentifier == snapshot.processIdentifier, !match.isTerminated
    else { return nil }
    return match.activationPolicy
  }

  func isListed() -> Bool {
    manager.runningApplications(activationPolicy: .regular).contains {
      $0.identity == snapshot.identity && $0.bundleIdentifier == snapshot.bundleIdentifier
    }
  }

  let baseline = PolicyReceipt.read(receipt)
  try require(
    baseline?.processId == snapshot.processIdentifier
      && baseline?.activationPolicy == NSApplication.ActivationPolicy.regular.rawValue,
    "Expected a regular Target baseline receipt for the owned PID")
  try await wait(timeout: .seconds(5), message: "AppKit did not see the regular Target") {
    nativePolicy() == .regular
  }
  try require(isListed(), "Manager did not list the regular Target before subscribing")

  let membershipChanges = Mutex(0)
  let membership = workspace.observe(\.runningApplications) { @Sendable _, _ in
    membershipChanges.withLock { $0 += 1 }
  }
  defer { membership.invalidate() }
  var changes: [(policy: NSApplication.ActivationPolicy?, listed: Bool)] = []
  let stream = manager.runningApplicationChanges()
  let observation = Task { @MainActor in
    for await _ in stream {
      changes.append((nativePolicy(), isListed()))
    }
  }
  defer { observation.cancel() }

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
