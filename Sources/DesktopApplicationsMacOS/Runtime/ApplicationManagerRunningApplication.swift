import AppKit

/// Provides running application metadata and effects for an injected runtime.
@MainActor
protocol ApplicationManagerRunningApplication {
  var processIdentifier: pid_t { get }
  var bundleIdentifier: String? { get }
  var displayName: String? { get }
  var isTerminated: Bool { get }
  var startTime: UInt64 { get }

  func activate(options: NSApplication.ActivationOptions) -> Bool
  func requestGracefulTermination() -> Bool
  func requestForcedTermination() -> Bool
  func requestHide() -> Bool
}
