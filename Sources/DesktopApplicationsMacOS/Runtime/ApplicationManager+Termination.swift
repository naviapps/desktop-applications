import Darwin
import DesktopApplications

extension ApplicationManager {
  /// Requests termination of a running application represented by a process snapshot.
  public func terminateApplication(
    _ snapshot: ApplicationSnapshot,
    mode: ApplicationTerminationMode = .graceful
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    Self.requestTermination(runningApplication(matching: snapshot), mode: mode)
  }

  /// Requests termination of a running application matching the process identifier.
  public func terminateApplication(
    processIdentifier: pid_t,
    mode: ApplicationTerminationMode = .graceful
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    Self.requestTermination(
      runningApplication(matchingProcessIdentifier: processIdentifier), mode: mode)
  }

  /// Requests termination of a running application after validating its bundle identifier.
  public func terminateApplication(
    processIdentifier: pid_t,
    expectedBundleIdentifier: String,
    mode: ApplicationTerminationMode = .graceful
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    Self.requestTermination(
      runningApplication(
        matchingProcessIdentifier: processIdentifier,
        expectedBundleIdentifier: expectedBundleIdentifier),
      mode: mode)
  }

  /// Requests termination of the first running application selected for the bundle identifier.
  public func terminateApplication(
    bundleIdentifier: String,
    mode: ApplicationTerminationMode = .graceful
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    Self.requestTermination(
      runningApplication(matchingBundleIdentifier: bundleIdentifier), mode: mode)
  }

  private static func requestTermination(
    _ lookup: RunningApplicationLookup,
    mode: ApplicationTerminationMode
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    applicationRequestResult(lookup) { application in
      switch mode {
      case .graceful: application.requestGracefulTermination()
      case .forced: application.requestForcedTermination()
      }
    }
  }
}
