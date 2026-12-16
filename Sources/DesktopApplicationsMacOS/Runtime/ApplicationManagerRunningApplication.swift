import AppKit

/// Provides the live operations DesktopApplications can request from a running application.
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

extension NSRunningApplication: ApplicationManagerRunningApplication {
  nonisolated var startTime: UInt64 {
    NativeApplicationRuntime.startTime(for: self)
  }

  var displayName: String? {
    localizedName
  }

  func requestGracefulTermination() -> Bool {
    terminate()
  }

  func requestForcedTermination() -> Bool {
    forceTerminate()
  }

  func requestHide() -> Bool { hide() }
}
