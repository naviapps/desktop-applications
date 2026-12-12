import DesktopApplications
import DesktopApplicationsMacOS
import Foundation

private struct AcceptanceFailure: Error {
  let message: String
}

private func require(_ condition: Bool, _ message: String) throws {
  guard condition else { throw AcceptanceFailure(message: message) }
}

private func requireHashableSendable<T: Hashable & Sendable>(_: T.Type) {}

@main
struct DesktopApplicationsConsumer {
  @MainActor
  static func main() throws {
    requireHashableSendable(ApplicationSnapshot.self)
    requireHashableSendable(ApplicationEvent.self)
    requireHashableSendable(ApplicationEvent.Lifecycle.self)
    requireHashableSendable(ApplicationRequestResult<ApplicationOperationError>.self)
    requireHashableSendable(ApplicationRequestResult<ApplicationLaunchError>.self)
    requireHashableSendable(ApplicationOperationError.self)
    requireHashableSendable(ApplicationLaunchError.self)
    requireHashableSendable(ApplicationTerminationMode.self)
    requireHashableSendable(ApplicationReconciliation.self)

    try verifyNamedInstallationLookup()
    let identifier = try ApplicationIdentifier(kind: .bundle, value: " com.example.consumer ")
    try require(identifier.value == "com.example.consumer", "Identifier normalization failed")

    let identity = ApplicationResourceIdentity(
      identifier: identifier, location: "/synthetic/Consumer.app", revision: "1", variant: "name")
    let cache = ApplicationResourceCache<String>()
    var loads = 0
    let first = try cache.value(for: identity) {
      loads += 1
      return "Consumer 日本語"
    }
    let invalid = try JSONDecoder().decode(
      ApplicationIdentifier.self, from: Data(#"{"kind":"bundle","value":" \t"}"#.utf8))
    do {
      try cache.invalidate(identifier: invalid)
      throw AcceptanceFailure(message: "Packaged cache accepted an invalid identifier")
    } catch DesktopApplicationsError.invalidInput("InvalidIdentifier") {}
    let cached = try cache.value(for: identity) {
      loads += 1
      return "Unexpected reload"
    }
    try require(first == "Consumer 日本語" && cached == first && loads == 1, "Cache hit failed")
    try cache.invalidate(identifier: identifier)
    let reloaded = try cache.value(for: identity) {
      loads += 1
      return "Reloaded"
    }
    try require(reloaded == "Reloaded" && loads == 2, "Cache invalidation failed")

    let recorded = ApplicationSnapshot(
      identity: ApplicationProcessIdentity(processID: 123, startTime: 456), identifier: identifier)
    let matching = try recorded.validationError(against: recorded)
    try require(matching == nil, "Matching synthetic process identity was rejected")
    let replacement = ApplicationSnapshot(
      identity: ApplicationProcessIdentity(processID: 123, startTime: 789), identifier: identifier,
      displayName: "Caf\u{e9}")
    let rejected = try recorded.validationError(against: replacement)
    try require(rejected == .targetChanged, "Reused synthetic process identity was accepted")

    let current = ApplicationState(applications: [replacement], frontmost: replacement.identity)
    let reconciled = try ApplicationState.empty.reconcile(current)
    try require(
      reconciled.state == current && reconciled.events.map(\.lifecycle) == [.launched, .activated],
      "Packaged lifecycle reconciliation failed")
    let newSpelling = ApplicationSnapshot(
      identity: replacement.identity, identifier: identifier, displayName: "Cafe\u{301}")
    let next = ApplicationState(applications: [newSpelling], frontmost: newSpelling.identity)
    let change = try reconciled.state.reconcile(next)
    try require(
      change.state == next && change.state != current && change.events.isEmpty,
      "Packaged reconciliation lost a display-name spelling change or emitted a lifecycle event")

    print("Standalone DesktopApplications and DesktopApplicationsMacOS acceptance passed.")
  }

  @MainActor
  private static func verifyNamedInstallationLookup() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: directory) }
    let name = "Consumer.app"
    let application = directory.appendingPathComponent(name)
    try files.createDirectory(at: application, withIntermediateDirectories: true)
    let manager = ApplicationManager()
    let found = manager.installedApplicationURL(named: name, searchDirectories: [directory.path])
    try require(
      found?.standardizedFileURL.path == application.path, "Owned application was not found")
  }
}
