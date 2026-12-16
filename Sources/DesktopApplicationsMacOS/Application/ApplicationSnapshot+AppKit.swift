import AppKit
import DesktopApplications

extension ApplicationSnapshot {
  /// Creates an application process snapshot from an AppKit running application.
  public init(runningApplication: NSRunningApplication) {
    if let snapshot = NativeApplicationRuntime.snapshot(for: runningApplication) {
      self = snapshot
      return
    }
    self.init(
      processIdentifier: runningApplication.processIdentifier,
      bundleIdentifier: runningApplication.bundleIdentifier,
      displayName: runningApplication.localizedName,
      isTerminated: runningApplication.isTerminated
    )
  }
}
