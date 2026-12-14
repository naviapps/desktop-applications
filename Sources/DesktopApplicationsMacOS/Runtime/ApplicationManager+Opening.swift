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
    guard let plan = ApplicationBundlePolicy.launchPlan(for: target) else {
      return .failed(.unresolved)
    }
    guard plan.kind != .invalidPath else { return .failed(.invalidPath) }

    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    configuration.allowsRunningApplicationSubstitution = plan.kind == .search
    if plan.kind == .explicitPath {
      let url = URL(fileURLWithPath: (target as NSString).expandingTildeInPath, isDirectory: true)
      let isDirectory = dependencies.pathIsDirectory(url)
      if Task.isCancelled { throw CancellationError() }
      guard let isDirectory else { return .failed(.pathNotFound) }
      guard isDirectory, ApplicationBundleResolver.hasApplicationExtension(url) else {
        return .failed(.invalidPath)
      }
      return try await launchResolvedBundle(
        at: url, configuration: configuration,
        failure: ApplicationTargetLaunchError.pathOpenFailed)
    }

    for lookup in plan.order {
      switch lookup {
      case .registered:
        let result = try await openRegisteredApplication(
          bundleIdentifier: target, configuration: configuration)
        if Task.isCancelled { throw CancellationError() }
        switch result {
        case .requestAccepted: return .requestAccepted
        case .failed(let error):
          if !ApplicationBundlePolicy.registrationFailure(error).tryInstalledName {
            return .failed(.registeredOpenFailed(error))
          }
        }
      case .named:
        guard let fileName = plan.bundleFileName else { continue }
        let url = ApplicationBundleResolver(searchDirectories: searchDirectories)
          .urlForApplication(
            bundleFileName: fileName, pathIsDirectory: dependencies.pathIsDirectory)
        if Task.isCancelled { throw CancellationError() }
        if let url {
          return try await launchResolvedBundle(
            at: url, configuration: configuration,
            failure: ApplicationTargetLaunchError.namedOpenFailed)
        }
      }
    }
    return .failed(.unresolved)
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
    guard let identifier = ApplicationBundleIdentifierInput.trimmedNonEmpty(bundleIdentifier)
    else { return .failed(.invalidBundleIdentifier) }

    var tried: Set<URL> = []
    var firstStale: ApplicationLaunchError?
    func attempt(_ url: URL) async throws(CancellationError)
      -> ApplicationRequestResult<ApplicationLaunchError>?
    {
      guard tried.insert(url.standardized).inserted else { return nil }
      let result = try await openApplication(
        at: url, expectedBundleIdentifier: identifier, configuration: configuration)
      if case .failed(let error) = result,
        ApplicationBundlePolicy.registrationFailure(error).tryAnotherRegistration
      {
        if firstStale == nil { firstStale = error }
        return nil
      }
      return result
    }

    if let preferred = installedApplicationURL(matchingBundleIdentifier: identifier),
      let result = try await attempt(preferred)
    {
      return result
    }
    if Task.isCancelled { throw CancellationError() }
    let registrations = dependencies.installedApplicationURLs(workspace, identifier)
    if Task.isCancelled { throw CancellationError() }
    for candidate in registrations {
      if let result = try await attempt(candidate) { return result }
    }
    return .failed(firstStale ?? .installedApplicationNotFound)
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
    try await requestOpening(
      validatedBundleURL(for: url, expectedBundleIdentifier: expectedBundleIdentifier),
      configuration: configuration)
  }

  private func validatedBundleURL(
    for url: URL, expectedBundleIdentifier: String?
  ) -> Result<URL, ApplicationLaunchError> {
    guard url.isFileURL, ApplicationBundleResolver.hasApplicationExtension(url) else {
      return .failure(.invalidApplicationBundleURL)
    }
    guard let isDirectory = dependencies.pathIsDirectory(url) else {
      return .failure(.applicationBundleNotFound)
    }
    guard isDirectory else { return .failure(.invalidApplicationBundleURL) }
    return validatedBundleURL(
      inBundleAt: url, expectedBundleIdentifier: expectedBundleIdentifier)
  }

  private func validatedBundleURL(
    inBundleAt url: URL, expectedBundleIdentifier: String? = nil
  ) -> Result<URL, ApplicationLaunchError> {
    if let expectedBundleIdentifier {
      // Check the bounded, uncached metadata before asking Foundation to open the bundle.
      let identifier =
        ApplicationBundleMetadata.installedInfo(at: url)["CFBundleIdentifier"]
        as? String
      guard identifier == expectedBundleIdentifier else {
        return .failure(.invalidApplicationBundleURL)
      }
    }
    guard
      let bundleInfo = dependencies.applicationBundleInfo(url),
      bundleInfo.packageType == "APPL",
      let executableURL = bundleInfo.executableURL,
      dependencies.executableFileExists(executableURL)
    else {
      return .failure(.invalidApplicationBundleURL)
    }
    return .success(url)
  }

  private func launchResolvedBundle(
    at url: URL,
    configuration: NSWorkspace.OpenConfiguration,
    failure: (ApplicationLaunchError) -> ApplicationTargetLaunchError
  ) async throws(CancellationError) -> ApplicationRequestResult<ApplicationTargetLaunchError> {
    let result = try await requestOpening(
      validatedBundleURL(inBundleAt: url),
      configuration: configuration)
    if Task.isCancelled { throw CancellationError() }
    switch result {
    case .requestAccepted: return .requestAccepted
    case .failed(let error): return .failed(failure(error))
    }
  }

  private func requestOpening(
    _ resolve: @autoclosure () -> Result<URL, ApplicationLaunchError>,
    configuration: NSWorkspace.OpenConfiguration
  ) async throws(CancellationError)
    -> ApplicationRequestResult<ApplicationLaunchError>
  {
    if Task.isCancelled { throw CancellationError() }
    let target = resolve()
    if Task.isCancelled { throw CancellationError() }
    let url: URL
    switch target {
    case .success(let value): url = value
    case .failure(let error): return .failed(error)
    }
    let request = ApplicationOpeningRequest()
    let isAccepted = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard request.begin(continuation) else { return }
        dependencies.requestConfiguredApplicationOpening(workspace, url, configuration) {
          request.finish($0)
        }
      }
    } onCancel: {
      request.finish(nil)
    }
    guard let isAccepted else { throw CancellationError() }
    return Self.requestResult(
      isAccepted: isAccepted,
      rejectedError: .requestRejected
    )
  }
}
