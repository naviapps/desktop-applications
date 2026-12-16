import AppKit
import DesktopApplications

extension ApplicationSnapshot {
  @MainActor
  init(runningApplication: any ApplicationManagerRunningApplication) {
    if let application = runningApplication as? NSRunningApplication {
      self.init(runningApplication: application)
      return
    }
    self.init(
      processIdentifier: runningApplication.processIdentifier,
      bundleIdentifier: runningApplication.bundleIdentifier,
      displayName: runningApplication.displayName,
      isTerminated: runningApplication.isTerminated,
      startTime: runningApplication.startTime
    )
  }
}
