import Darwin
import DesktopApplications

extension ApplicationManager {
  func frontmostRunningApplication() -> (any ApplicationManagerRunningApplication)? {
    Self.liveApplication(dependencies.frontmostApplication(workspace))
  }

  func runningApplication(
    matchingProcessIdentifier processIdentifier: pid_t
  ) -> (any ApplicationManagerRunningApplication)? {
    guard processIdentifier > 0 else { return nil }
    return Self.liveApplication(
      dependencies.runningApplication(processIdentifier), matching: processIdentifier)
  }

  private static func liveApplication(
    _ application: (any ApplicationManagerRunningApplication)?,
    matching expected: pid_t? = nil
  ) -> (any ApplicationManagerRunningApplication)? {
    guard let application else { return nil }
    let identifier = application.processIdentifier
    guard identifier > 0, expected == nil || identifier == expected, !application.isTerminated
    else {
      return nil
    }
    return application
  }

  static func snapshot(
    for application: any ApplicationManagerRunningApplication
  ) -> ApplicationSnapshot? {
    guard liveApplication(application) != nil else { return nil }
    return ApplicationSnapshot(runningApplication: application)
  }

  func runningApplications(
    matchingBundleIdentifier bundleIdentifier: String
  ) -> [any ApplicationManagerRunningApplication] {
    dependencies
      .runningApplications(bundleIdentifier)
      .filter { application in
        guard Self.liveApplication(application) != nil else { return false }
        return application.bundleIdentifier == bundleIdentifier
      }
  }
}
