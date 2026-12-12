import Darwin
import DesktopApplications

typealias RunningApplicationLookup = Result<
  any ApplicationManagerRunningApplication, ApplicationOperationError
>

extension ApplicationManager {
  static func applicationRequestResult(
    _ applicationLookupResult: RunningApplicationLookup,
    request: (any ApplicationManagerRunningApplication) -> Bool
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    switch applicationLookupResult {
    case .success(let application):
      requestResult(isAccepted: request(application), rejectedError: .requestRejected)
    case .failure(let error):
      .failed(error)
    }
  }

  func currentApplicationLookupResult() -> RunningApplicationLookup {
    Self.liveApplication(dependencies.currentApplication())
  }

  func runningApplication(
    matchingProcessIdentifier processIdentifier: pid_t
  ) -> RunningApplicationLookup {
    guard processIdentifier > 0 else {
      return .failure(.invalidProcessIdentifier)
    }
    return Self.liveApplication(
      dependencies.runningApplication(processIdentifier), matching: processIdentifier)
  }

  private static func liveApplication(
    _ application: (any ApplicationManagerRunningApplication)?,
    matching expected: pid_t? = nil
  ) -> RunningApplicationLookup {
    guard let application else { return .failure(.applicationNotFound) }
    let identifier = application.processIdentifier
    if let expected, identifier != expected {
      return .failure(.applicationNotFound)
    }
    guard identifier > 0 else { return .failure(.invalidProcessIdentifier) }
    guard !application.isTerminated else {
      return .failure(.applicationTerminated)
    }
    return .success(application)
  }

  func runningApplication(
    matchingProcessIdentifier processIdentifier: pid_t,
    expectedBundleIdentifier: String
  ) -> RunningApplicationLookup {
    guard let expected = try? ApplicationIdentifier(kind: .bundle, value: expectedBundleIdentifier)
    else {
      return .failure(.invalidBundleIdentifier)
    }
    switch runningApplication(matchingProcessIdentifier: processIdentifier) {
    case .failure(let error):
      return .failure(error)
    case .success(let application):
      let snapshot = ApplicationSnapshot(runningApplication: application)
      guard let identifier = snapshot.identifier else {
        return .failure(.applicationBundleIdentifierUnavailable)
      }
      guard identifier == expected else {
        return .failure(.applicationBundleIdentifierMismatch)
      }
      return runningApplication(matching: snapshot, identifierValidated: true)
    }
  }

  func runningApplication(
    matching snapshot: ApplicationSnapshot
  ) -> RunningApplicationLookup {
    runningApplication(matching: snapshot, identifierValidated: false)
  }

  private func runningApplication(
    matching snapshot: ApplicationSnapshot, identifierValidated: Bool
  ) -> RunningApplicationLookup {
    guard snapshot.processIdentifier > 0 else {
      return .failure(.invalidProcessIdentifier)
    }
    guard !snapshot.isTerminated else {
      return .failure(.applicationTerminated)
    }
    if !identifierValidated, let identifier = snapshot.bundleIdentifier,
      ApplicationBundleIdentifierInput.trimmedNonEmpty(identifier) == nil
    {
      return .failure(.invalidBundleIdentifier)
    }
    let application: any ApplicationManagerRunningApplication
    switch runningApplication(matchingProcessIdentifier: snapshot.processIdentifier) {
    case .success(let value): application = value
    case .failure(let error): return .failure(error)
    }
    do {
      switch try snapshot.validationError(
        against: ApplicationSnapshot(runningApplication: application))
      {
      case nil: break
      case .invalidProcessID: return .failure(.invalidProcessIdentifier)
      case .invalidIdentifier: return .failure(.invalidBundleIdentifier)
      case .identityUnavailable: return .failure(.processIdentityUnavailable)
      case .targetChanged, .duplicateProcess: return .failure(.processIdentityMismatch)
      case .identifierUnavailable: return .failure(.applicationBundleIdentifierUnavailable)
      case .identifierMismatch: return .failure(.applicationBundleIdentifierMismatch)
      case .terminated: return .failure(.applicationTerminated)
      }
    } catch {
      return .failure(.processIdentityUnavailable)
    }
    return .success(application)
  }

  func runningApplication(
    matchingBundleIdentifier bundleIdentifier: String
  ) -> RunningApplicationLookup {
    guard let bundleIdentifier = ApplicationBundleIdentifierInput.trimmedNonEmpty(bundleIdentifier)
    else {
      return .failure(.invalidBundleIdentifier)
    }
    guard let application = runningApplications(matchingBundleIdentifier: bundleIdentifier).first
    else {
      return .failure(.applicationNotFound)
    }
    return .success(application)
  }

  static func snapshot(
    for application: any ApplicationManagerRunningApplication
  ) -> ApplicationSnapshot? {
    guard case .success = liveApplication(application) else { return nil }
    return ApplicationSnapshot(runningApplication: application)
  }

  func runningApplications(
    matchingBundleIdentifier bundleIdentifier: String
  ) -> [any ApplicationManagerRunningApplication] {
    dependencies
      .runningApplications(bundleIdentifier)
      .filter { application in
        guard case .success = Self.liveApplication(application) else { return false }
        return application.bundleIdentifier == bundleIdentifier
      }
  }
}
