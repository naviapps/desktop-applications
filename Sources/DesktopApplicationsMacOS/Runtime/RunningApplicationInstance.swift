import AppKit

/// A recorded instance of a running macOS application with a known launch date.
public struct RunningApplicationInstance: Sendable {
  public let processIdentifier: pid_t
  public let bundleIdentifier: String?
  private let application: any RunningApplicationInstanceRecord
  private let launchDate: Date

  /// Records a live application and its exact launch date. This may run off the main actor.
  public nonisolated static func capture(processIdentifier: pid_t) -> Self? {
    guard processIdentifier > 0 else { return nil }
    return Self(
      processIdentifier: processIdentifier,
      application: NativeApplicationRuntime.runningApplication(processIdentifier: processIdentifier)
    )
  }

  /// Records the application that is currently frontmost.
  @MainActor
  public static func captureFrontmost() -> Self? {
    guard let application = NativeApplicationRuntime.frontmostApplication(in: .shared) else {
      return nil
    }
    return Self(processIdentifier: application.processIdentifier, application: application)
  }

  /// Checks whether the process still represents this recorded instance. This may run off the main actor.
  public nonisolated func isCurrent() -> Bool {
    matches(NativeApplicationRuntime.runningApplication(processIdentifier: processIdentifier))
  }

  /// Checks whether the same application instance is still frontmost.
  @MainActor
  public func isCurrentFrontmost() -> Bool {
    matches(NativeApplicationRuntime.frontmostApplication(in: .shared))
  }

  nonisolated init?(processIdentifier: pid_t, application: (any RunningApplicationInstanceRecord)?)
  {
    guard processIdentifier > 0, let application,
      application.processIdentifier == processIdentifier, !application.isTerminated,
      let launchDate = application.launchDate
    else { return nil }
    self.processIdentifier = processIdentifier
    bundleIdentifier = application.bundleIdentifier
    self.application = application
    self.launchDate = launchDate
  }

  nonisolated func matches(_ lookup: @autoclosure () -> (any RunningApplicationInstanceRecord)?)
    -> Bool
  {
    guard !application.isTerminated, let current = lookup(), !current.isTerminated,
      current.processIdentifier == processIdentifier
    else { return false }
    return current.launchDate == launchDate
  }
}

protocol RunningApplicationInstanceRecord: Sendable {
  var processIdentifier: pid_t { get }
  var bundleIdentifier: String? { get }
  var launchDate: Date? { get }
  var isTerminated: Bool { get }
}

extension NSRunningApplication: RunningApplicationInstanceRecord {}
