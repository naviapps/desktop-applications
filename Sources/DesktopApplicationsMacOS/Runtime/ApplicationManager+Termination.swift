import DesktopApplications

extension ApplicationManager {
  /// Requests termination of a running application represented by a process snapshot.
  public func terminateApplication(
    _ snapshot: ApplicationSnapshot,
    mode: ApplicationTerminationMode = .graceful
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    Self.applicationRequestResult(runningApplication(matching: snapshot)) { application in
      switch mode {
      case .graceful: application.requestGracefulTermination()
      case .forced: application.requestForcedTermination()
      }
    }
  }
}
