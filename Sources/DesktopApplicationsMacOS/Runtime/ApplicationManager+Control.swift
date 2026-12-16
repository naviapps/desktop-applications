import AppKit
import DesktopApplications

extension ApplicationManager {
  /// Activates the current application.
  public func activateCurrentApplication(
    options: NSApplication.ActivationOptions = []
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    NativeApplicationRuntime.activateCurrentApplication(options: options)
  }

  /// Activates a running application represented by a process snapshot.
  public func activateApplication(
    _ snapshot: ApplicationSnapshot,
    options: NSApplication.ActivationOptions = []
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    NativeApplicationRuntime.control(snapshot, operation: .activate, options: options)
  }

  /// Requests hiding only after revalidating the recorded application process.
  public func hideApplication(_ snapshot: ApplicationSnapshot)
    -> ApplicationRequestResult<ApplicationOperationError>
  {
    NativeApplicationRuntime.control(snapshot, operation: .hide)
  }

  /// Requests termination of a running application represented by a process snapshot.
  public func terminateApplication(
    _ snapshot: ApplicationSnapshot,
    mode: ApplicationTerminationMode = .graceful
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    switch mode {
    case .graceful:
      NativeApplicationRuntime.control(snapshot, operation: .terminate)
    case .forced:
      NativeApplicationRuntime.control(snapshot, operation: .forceTerminate)
    }
  }
}
