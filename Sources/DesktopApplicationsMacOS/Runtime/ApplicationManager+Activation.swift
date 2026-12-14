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

  private static func requestActivation(
    _ application: RunningApplicationLookup, options: NSApplication.ActivationOptions
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    applicationRequestResult(application) { $0.activate(options: options) }
  }
}
