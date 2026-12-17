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

    try verifyNamedInstallationLookup()
    let identifier = try ApplicationIdentifier(kind: .bundle, value: " com.example.consumer ")
    try require(identifier.value == "com.example.consumer", "Identifier normalization failed")

    let recorded = ApplicationSnapshot(
      identity: ApplicationProcessIdentity(processID: 123, startTime: 456), identifier: identifier)
    let matching = try recorded.validationError(against: recorded)
    try require(matching == nil, "Matching synthetic process identity was rejected")
    let replacement = ApplicationSnapshot(
      identity: ApplicationProcessIdentity(processID: 123, startTime: 789), identifier: identifier,
      displayName: "Caf\u{e9}")
    let rejected = try recorded.validationError(against: replacement)
    try require(rejected == .targetChanged, "Reused synthetic process identity was accepted")

    let newSpelling = ApplicationSnapshot(
      identity: replacement.identity, identifier: identifier, displayName: "Cafe\u{301}")
    try require(
      replacement != newSpelling, "Snapshot equality lost the recorded display-name spelling")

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
