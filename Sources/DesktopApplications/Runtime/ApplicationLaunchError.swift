/// Describes why launching an application failed.
public enum ApplicationLaunchError: String, Error, Sendable, Equatable, Hashable {
  /// The application opening request received a URL that is not a valid application bundle.
  case invalidApplicationBundleURL
  /// The bundle identifier is blank after trimming whitespace.
  case invalidBundleIdentifier
  /// No installed application matches the bundle identifier.
  case installedApplicationNotFound
  /// No application bundle exists at the requested URL.
  case applicationBundleNotFound
  /// The underlying opening request was rejected.
  case requestRejected
}

/// Describes why a macOS launch target could not be resolved or opened.
public enum ApplicationTargetLaunchError: Error, Sendable, Equatable, Hashable {
  /// No item exists at the explicitly selected path.
  case pathNotFound
  /// The explicit path does not identify an application bundle directory.
  case invalidPath
  /// Neither installed name nor bundle identifier resolved to an application.
  case unresolved
  /// The application selected by path did not pass validation or open.
  case pathOpenFailed(ApplicationLaunchError)
  /// The application selected by name did not pass validation or open.
  case namedOpenFailed(ApplicationLaunchError)
  /// The registered application did not pass validation or open.
  case registeredOpenFailed(ApplicationLaunchError)
}
