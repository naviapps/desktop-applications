import AppKit
import DesktopApplications
import Synchronization

class FixtureApplication: NSRunningApplication, @unchecked Sendable {
  private let snapshot: ApplicationSnapshot
  private let policy: NSApplication.ActivationPolicy

  init(_ snapshot: ApplicationSnapshot, policy: NSApplication.ActivationPolicy = .regular) {
    self.snapshot = snapshot
    self.policy = policy
    super.init()
  }

  override var processIdentifier: pid_t { snapshot.processIdentifier }
  override var bundleIdentifier: String? { snapshot.bundleIdentifier }
  override var localizedName: String? { snapshot.displayName }
  override var isTerminated: Bool { snapshot.isTerminated }
  override var activationPolicy: NSApplication.ActivationPolicy { policy }
  override var launchDate: Date? {
    let startTime = snapshot.identity.startTime
    guard startTime != 0 else { return nil }
    return Date(timeIntervalSince1970: Double(startTime) / 1_000_000)
  }
}

final class RegistrationWorkspace: NSWorkspace, @unchecked Sendable {
  private let bundleIdentifier: String
  private let preferred: URL?
  private let registered: [URL]
  private let lookups = Mutex<[String]>([])

  init(bundleIdentifier: String, preferred: URL?, registered: [URL] = []) {
    self.bundleIdentifier = bundleIdentifier
    self.preferred = preferred
    self.registered = registered
    super.init()
  }

  var lookedUpBundleIdentifiers: [String] { lookups.withLock { $0 } }

  override func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? {
    lookups.withLock { $0.append(bundleIdentifier) }
    return bundleIdentifier == self.bundleIdentifier ? preferred : nil
  }

  override func urlsForApplications(withBundleIdentifier bundleIdentifier: String) -> [URL] {
    lookups.withLock { $0.append(bundleIdentifier) }
    return bundleIdentifier == self.bundleIdentifier ? registered : []
  }
}
