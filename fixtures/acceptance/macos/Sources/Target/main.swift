import AppKit
import Darwin
import Foundation

private func watchOwner(_ owner: pid_t) {
  // A killed or timed-out Host must not leave this owned target behind.
  let deadline = ContinuousClock.now + .seconds(60)
  Thread.detachNewThread {
    while kill(owner, 0) == 0 && ContinuousClock.now < deadline {
      Thread.sleep(forTimeInterval: 0.1)
    }
    _exit(1)
  }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
  let receipt: URL
  let refusesClose: Bool
  let policyCommand: URL?
  var closeRequests = 0
  var window: NSWindow?
  private var requestedPolicy: NSApplication.ActivationPolicy?
  private var policyRequestAccepted = false

  init(receipt: URL, refusesClose: Bool, policyCommand: URL?) {
    self.receipt = receipt
    self.refusesClose = refusesClose
    self.policyCommand = policyCommand
  }

  func applicationDidFinishLaunching(_: Notification) {
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 520, height: 280),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "DesktopApplications owned acceptance"
    window.makeKeyAndOrderFront(nil)
    self.window = window
    record()
    if let policyCommand {
      watchPolicyCommands(at: policyCommand)
    }
  }

  func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
    closeRequests += 1
    record()
    return refusesClose ? .terminateCancel : .terminateNow
  }

  func record() {
    let data = try! JSONSerialization.data(withJSONObject: [
      "processId": ProcessInfo.processInfo.processIdentifier,
      "closeRequests": closeRequests, "refusesClose": refusesClose,
      "activationPolicy": NSApplication.shared.activationPolicy().rawValue,
      "requestedPolicy": requestedPolicy?.rawValue ?? -1,
      "policyRequestAccepted": policyRequestAccepted,
    ])
    try! data.write(to: receipt, options: .atomic)
  }

  private func watchPolicyCommands(at command: URL) {
    Task { @MainActor in
      while !Task.isCancelled {
        if let value = try? String(contentsOf: command, encoding: .utf8),
          let rawValue = Int(value),
          let policy = NSApplication.ActivationPolicy(rawValue: rawValue),
          policy == .accessory || policy == .regular,
          policy != requestedPolicy
        {
          requestedPolicy = policy
          policyRequestAccepted = NSApplication.shared.setActivationPolicy(policy)
          record()
        }
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
  }
}

guard (3...5).contains(CommandLine.arguments.count) else {
  fatalError(
    "Expected an owned receipt and close mode, optionally the owner PID and policy command")
}
if CommandLine.arguments.count >= 4 {
  guard let owner = pid_t(CommandLine.arguments[3]), owner > 0 else {
    fatalError("Expected the owned Host PID")
  }
  watchOwner(owner)
}
let app = NSApplication.shared
let delegate = Delegate(
  receipt: URL(fileURLWithPath: CommandLine.arguments[1]),
  refusesClose: CommandLine.arguments[2] == "refuse",
  policyCommand: CommandLine.arguments.count == 5
    ? URL(fileURLWithPath: CommandLine.arguments[4]) : nil)
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
withExtendedLifetime(delegate) {}
