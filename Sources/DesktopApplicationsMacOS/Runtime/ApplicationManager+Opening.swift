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

    let isExplicitPath = target.hasPrefix("~") || target.contains("/")
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    configuration.allowsRunningApplicationSubstitution = !isExplicitPath
    if isExplicitPath {
      guard !target.utf8.contains(0) else { return .failed(.invalidPath) }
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

    let preferBundleIdentifier = target.contains(".")
    for useBundleIdentifier in [preferBundleIdentifier, !preferBundleIdentifier] {
      if useBundleIdentifier {
        let result = try await openRegisteredApplication(
          bundleIdentifier: target, configuration: configuration)
        if Task.isCancelled { throw CancellationError() }
        switch result {
        case .requestAccepted: return .requestAccepted
        case .failed(.installedApplicationNotFound), .failed(.invalidBundleIdentifier): break
        case .failed(let error): return .failed(.registeredOpenFailed(error))
        }
      } else {
        let url = installedApplicationURL(named: target, searchDirectories: searchDirectories)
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

  /// Validates and opens an installed application matching the bundle identifier.
  /// Rejects a standard macOS bundle whose readable identifier differs from the request.
  public func openApplication(bundleIdentifier: String) -> ApplicationRequestResult<
    ApplicationLaunchError
  > {
    requestOpening(validatedInstalledApplicationURL(bundleIdentifier: bundleIdentifier))
  }

  /// Validates and opens the application bundle at the file URL.
  public func openApplication(at url: URL) -> ApplicationRequestResult<ApplicationLaunchError> {
    requestOpening(validatedExecutableURL(for: url).map { _ in url })
  }

  /// Validates and opens an installed application asynchronously.
  /// Throws `CancellationError` if cancellation wins completion. A dispatched
  /// OS request may still launch the application after the wait is cancelled.
  public func openApplication(
    bundleIdentifier: String,
    configuration: NSWorkspace.OpenConfiguration
  ) async throws(CancellationError) -> ApplicationRequestResult<ApplicationLaunchError> {
    try await requestOpening(
      validatedInstalledApplicationURL(bundleIdentifier: bundleIdentifier),
      configuration: configuration)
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
      switch result {
      case .failed(let error)
      where error == .applicationBundleNotFound
        || error == .invalidApplicationBundleURL:
        if firstStale == nil { firstStale = error }
        return nil
      default:
        return result
      }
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
      validatedExecutableURL(for: url, expectedBundleIdentifier: expectedBundleIdentifier)
        .map { _ in url },
      configuration: configuration)
  }

  private func validatedExecutableURL(
    for url: URL, expectedBundleIdentifier: String? = nil
  ) -> Result<URL, ApplicationLaunchError> {
    guard url.isFileURL, ApplicationBundleResolver.hasApplicationExtension(url) else {
      return .failure(.invalidApplicationBundleURL)
    }
    guard let isDirectory = dependencies.pathIsDirectory(url) else {
      return .failure(.applicationBundleNotFound)
    }
    guard isDirectory else { return .failure(.invalidApplicationBundleURL) }
    return validatedExecutableURL(
      inBundleAt: url, expectedBundleIdentifier: expectedBundleIdentifier)
  }

  private func validatedExecutableURL(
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
    return .success(executableURL)
  }

  private func launchResolvedBundle(
    at url: URL,
    configuration: NSWorkspace.OpenConfiguration,
    failure: (ApplicationLaunchError) -> ApplicationTargetLaunchError
  ) async throws(CancellationError) -> ApplicationRequestResult<ApplicationTargetLaunchError> {
    let result = try await requestOpening(
      validatedExecutableURL(inBundleAt: url).map { _ in url },
      configuration: configuration)
    if Task.isCancelled { throw CancellationError() }
    switch result {
    case .requestAccepted: return .requestAccepted
    case .failed(let error): return .failed(failure(error))
    }
  }

  private func validatedInstalledApplicationURL(
    bundleIdentifier: String
  ) -> Result<URL, ApplicationLaunchError> {
    guard let bundleIdentifier = ApplicationBundleIdentifierInput.trimmedNonEmpty(bundleIdentifier)
    else {
      return .failure(.invalidBundleIdentifier)
    }
    guard
      let appURL = installedApplicationURL(matchingBundleIdentifier: bundleIdentifier)
    else {
      return .failure(.installedApplicationNotFound)
    }
    let executableURL: URL
    switch validatedExecutableURL(for: appURL) {
    case .success(let url): executableURL = url
    case .failure(let error): return .failure(error)
    }
    if let identifier = installedLaunchIdentifier(at: appURL, executableURL: executableURL),
      !Self.matchesBundleIdentifier(identifier, bundleIdentifier)
    {
      return .failure(.installedApplicationNotFound)
    }
    return .success(appURL)
  }

  private func installedLaunchIdentifier(at appURL: URL, executableURL: URL) -> String? {
    let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
    let executableDirectory = contents.appendingPathComponent("MacOS", isDirectory: true)
    guard
      executableURL.deletingLastPathComponent().standardizedFileURL.path
        == executableDirectory.standardizedFileURL.path
    else { return nil }

    let plist = ApplicationBundleMetadata.infoPlistURL(
      for: appURL, fileExists: dependencies.fileExists)
    return ApplicationBundleIdentifierInput.identifier(inInfoPlistAt: plist)
  }

  private static func matchesBundleIdentifier(_ actual: String, _ expected: String) -> Bool {
    // Apple's case-insensitive bundle identifier alphabet uses ASCII letters.
    func lowercaseASCII(_ byte: UInt8) -> UInt8 {
      (65...90).contains(byte) ? byte + 32 : byte
    }
    return actual.utf8.elementsEqual(expected.utf8) { lowercaseASCII($0) == lowercaseASCII($1) }
  }

  private func requestOpening(_ target: Result<URL, ApplicationLaunchError>)
    -> ApplicationRequestResult<ApplicationLaunchError>
  {
    switch target {
    case .success(let url):
      Self.requestResult(
        isAccepted: dependencies.requestOpening(workspace, url), rejectedError: .requestRejected)
    case .failure(let error): .failed(error)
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
