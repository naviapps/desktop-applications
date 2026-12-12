import DesktopApplications

extension ApplicationManager {
  /// Requests hiding only after revalidating the recorded application process.
  public func hideApplication(_ snapshot: ApplicationSnapshot)
    -> ApplicationRequestResult<ApplicationOperationError>
  {
    Self.applicationRequestResult(runningApplication(matching: snapshot)) { $0.requestHide() }
  }
}
