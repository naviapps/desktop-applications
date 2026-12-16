import Darwin

/// Provides running application metadata for an injected query.
@MainActor
protocol ApplicationManagerRunningApplication {
  var processIdentifier: pid_t { get }
  var bundleIdentifier: String? { get }
  var displayName: String? { get }
  var isTerminated: Bool { get }
  var startTime: UInt64 { get }
}
