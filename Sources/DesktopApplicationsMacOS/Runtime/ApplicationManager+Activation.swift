import AppKit
import DesktopApplications

extension ApplicationManager {
  /// Activates the current application.
  public func activateCurrentApplication(
    options: NSApplication.ActivationOptions = []
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    Self.requestActivation(currentApplicationLookupResult(), options: options)
  }

  /// Activates a running application represented by a process snapshot.
  public func activateApplication(
    _ snapshot: ApplicationSnapshot,
    options: NSApplication.ActivationOptions = []
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    Self.requestActivation(runningApplication(matching: snapshot), options: options)
  }

  /// Activates a running application matching the process identifier.
  public func activateApplication(
    processIdentifier: pid_t,
    options: NSApplication.ActivationOptions = []
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    Self.requestActivation(
      runningApplication(matchingProcessIdentifier: processIdentifier), options: options)
  }

  /// Activates a running application matching the process identifier and expected bundle identifier.
  public func activateApplication(
    processIdentifier: pid_t,
    expectedBundleIdentifier: String,
    options: NSApplication.ActivationOptions = []
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    Self.requestActivation(
      runningApplication(
        matchingProcessIdentifier: processIdentifier,
        expectedBundleIdentifier: expectedBundleIdentifier),
      options: options)
  }

  /// Activates the first running application selected for the bundle identifier.
  public func activateApplication(
    bundleIdentifier: String,
    options: NSApplication.ActivationOptions = []
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    Self.requestActivation(
      runningApplication(matchingBundleIdentifier: bundleIdentifier), options: options)
  }

  private static func requestActivation(
    _ application: RunningApplicationLookup, options: NSApplication.ActivationOptions
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    applicationRequestResult(application) { $0.activate(options: options) }
  }
}
