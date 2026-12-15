import CDesktopApplications

extension ApplicationSnapshot {
  /// Validates recorded metadata against a fresh native snapshot in Rust.
  public func validationError(against actual: Self) throws -> ApplicationTargetValidationError? {
    try NativeCore.requireABI()
    let status = withNativeTarget { expected in
      actual.withNativeTarget { desktop_applications_validate_target(expected, $0) }
    }
    switch status {
    case DesktopApplicationsValidationStatus_Success: return nil
    case DesktopApplicationsValidationStatus_InvalidIdentifier: return .invalidIdentifier
    case DesktopApplicationsValidationStatus_InvalidProcessId: return .invalidProcessID
    case DesktopApplicationsValidationStatus_IdentityUnavailable: return .identityUnavailable
    case DesktopApplicationsValidationStatus_TargetChanged: return .targetChanged
    case DesktopApplicationsValidationStatus_IdentifierUnavailable: return .identifierUnavailable
    case DesktopApplicationsValidationStatus_IdentifierMismatch: return .identifierMismatch
    case DesktopApplicationsValidationStatus_Terminated: return .terminated
    case DesktopApplicationsValidationStatus_DuplicateProcess: return .duplicateProcess
    default: throw DesktopApplicationsError.nativeFailure
    }
  }

  private func withNativeTarget<Result>(_ body: (DesktopApplicationsTargetView) -> Result) -> Result
  {
    var target = DesktopApplicationsTargetView(
      process_id: identity.processID, start_time: identity.startTime,
      terminated: isTerminated ? 1 : 0, identifier: nil)
    guard let identifier else { return body(target) }
    return identifier.withNativeIdentifier { native in
      withUnsafePointer(to: native) {
        target.identifier = $0
        return body(target)
      }
    }
  }
}
