import AppKit
import DesktopApplications
import Foundation

extension ApplicationManager {

  /// Launches an explicit path, a registered bundle identifier, or an installed name.
  /// An input containing a slash or starting with a tilde selects a path. Otherwise
  /// a dotted input tries the registry first and other inputs try the name first.
  /// Cancellation ends the wait without withdrawing a dispatched OS request.
  public func launchApplication(
    _ target: String, searchDirectories: [String] = defaultSearchDirectories
  ) async throws(CancellationError) -> ApplicationRequestResult<ApplicationTargetLaunchError> {
    if Task.isCancelled { throw CancellationError() }
    let result = NativeApplicationRuntime.resolveOpening(
      .launch(target, searchDirectories: searchDirectories), in: workspace)
    if Task.isCancelled { throw CancellationError() }
    switch result {
    case .failure(.cancelled): throw CancellationError()
    case .failure(.invalidPath): return .failed(.invalidPath)
    case .failure(.pathNotFound): return .failed(.pathNotFound)
    case .failure(.unresolved), .failure(.invalidInput): return .failed(.unresolved)
    case .failure(.bundle(let error, let source)): return .failed(source.targetFailure(error))
    case .success(let opening):
      let result = try await requestOpening(opening)
      if Task.isCancelled { throw CancellationError() }
      switch result {
      case .requestAccepted: return .requestAccepted
      case .failed(let error): return .failed(opening.source.targetFailure(error))
      }
    }
  }

  /// Tries the preferred registered application, then other installations in registry order.
  /// Each distinct URL must have fresh metadata matching the trimmed identifier exactly.
  /// Missing or invalid bundles allow another attempt. An OS rejection ends the search.
  /// Throws `CancellationError` if cancelled before dispatch or while awaiting the OS.
  public func openRegisteredApplication(
    bundleIdentifier: String,
    configuration: NSWorkspace.OpenConfiguration
  ) async throws(CancellationError) -> ApplicationRequestResult<ApplicationLaunchError> {
    if Task.isCancelled { throw CancellationError() }
    return try await openResolvedApplication(
      NativeApplicationRuntime.resolveOpening(
        .registered(bundleIdentifier, configuration), in: workspace),
      inputFailure: .invalidBundleIdentifier)
  }

  /// Validates and opens the application bundle asynchronously.
  /// An expected identifier must match fresh bundle metadata, using the supplied spelling.
  /// A missing or different identifier returns `invalidApplicationBundleURL`.
  /// Throws `CancellationError` if cancellation wins completion. Cancellation
  /// ends the wait without withdrawing a dispatched OS request.
  public func openApplication(
    at url: URL,
    expectedBundleIdentifier: String? = nil,
    configuration: NSWorkspace.OpenConfiguration
  ) async throws(CancellationError) -> ApplicationRequestResult<ApplicationLaunchError> {
    if Task.isCancelled { throw CancellationError() }
    return try await openResolvedApplication(
      NativeApplicationRuntime.resolveOpening(
        .bundle(url, expectedIdentifier: expectedBundleIdentifier, configuration), in: workspace),
      inputFailure: .invalidApplicationBundleURL)
  }

  private func openResolvedApplication(
    _ result: Result<NativeApplicationRuntime.Opening, NativeApplicationRuntime.OpeningFailure>,
    inputFailure: ApplicationLaunchError
  ) async throws(CancellationError) -> ApplicationRequestResult<ApplicationLaunchError> {
    if Task.isCancelled { throw CancellationError() }
    switch result {
    case .success(let opening): return try await requestOpening(opening)
    case .failure(.cancelled): throw CancellationError()
    case .failure(.bundle(let error, _)): return .failed(error)
    case .failure: return .failed(inputFailure)
    }
  }

  private func requestOpening(_ opening: NativeApplicationRuntime.Opening)
    async throws(CancellationError) -> ApplicationRequestResult<ApplicationLaunchError>
  {
    guard let request = ApplicationOpeningRequest() else { return .failed(.requestRejected) }
    let isAccepted = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard request.begin(continuation) else { return }
        dependencies.requestConfiguredApplicationOpening(
          workspace, opening.url, opening.configuration
        ) {
          request.complete($0)
        }
      }
    } onCancel: {
      request.cancel()
    }
    guard let isAccepted else { throw CancellationError() }
    return isAccepted ? .requestAccepted : .failed(.requestRejected)
  }
}
