import Darwin

@testable import DesktopApplicationsMacOS

@MainActor
final class FakeRuntimeRunningApplication: ApplicationManagerRunningApplication {
  let startTime: UInt64 = 1
  let processIdentifier: pid_t
  let bundleIdentifier: String?
  let displayName: String?
  let isTerminated: Bool

  init(
    processIdentifier: pid_t = 123,
    bundleIdentifier: String? = "com.example.app",
    displayName: String? = "Example",
    isTerminated: Bool = false
  ) {
    self.processIdentifier = processIdentifier
    self.bundleIdentifier = bundleIdentifier
    self.displayName = displayName
    self.isTerminated = isTerminated
  }
}
