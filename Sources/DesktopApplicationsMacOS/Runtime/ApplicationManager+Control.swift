import AppKit
import DesktopApplications

extension ApplicationManager {
  /// Activates the current application.
  public func activateCurrentApplication(
    options: NSApplication.ActivationOptions = []
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    if dependencies.usesNativeRuntime {
      return NativeApplicationRuntime.activateCurrentApplication(options: options)
    }
    return Self.applicationRequestResult(currentApplicationLookupResult()) {
      $0.activate(options: options)
    }
  }

  /// Activates a running application represented by a process snapshot.
  public func activateApplication(
    _ snapshot: ApplicationSnapshot,
    options: NSApplication.ActivationOptions = []
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    requestControl(snapshot, operation: .activate, options: options) {
      $0.activate(options: options)
    }
  }

  /// Requests hiding only after revalidating the recorded application process.
  public func hideApplication(_ snapshot: ApplicationSnapshot)
    -> ApplicationRequestResult<ApplicationOperationError>
  {
    requestControl(snapshot, operation: .hide) { $0.requestHide() }
  }

  /// Requests termination of a running application represented by a process snapshot.
  public func terminateApplication(
    _ snapshot: ApplicationSnapshot,
    mode: ApplicationTerminationMode = .graceful
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    switch mode {
    case .graceful:
      requestControl(snapshot, operation: .terminate) { $0.requestGracefulTermination() }
    case .forced:
      requestControl(snapshot, operation: .forceTerminate) { $0.requestForcedTermination() }
    }
  }

  private func requestControl(
    _ snapshot: ApplicationSnapshot, operation: NativeApplicationRuntime.Control,
    options: NSApplication.ActivationOptions = [],
    request: (any ApplicationManagerRunningApplication) -> Bool
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    if dependencies.usesNativeRuntime {
      return NativeApplicationRuntime.control(snapshot, operation: operation, options: options)
    }
    return Self.applicationRequestResult(runningApplication(matching: snapshot), request: request)
  }
}
