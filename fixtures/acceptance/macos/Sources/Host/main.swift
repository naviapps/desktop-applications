import AppKit
import DesktopApplications
import Foundation

@testable import DesktopApplicationsMacOS

enum AcceptanceError: Error { case failed(String) }
func require(_ condition: Bool, _ message: String) throws {
  guard condition else { throw AcceptanceError.failed(message) }
}
@MainActor
func wait(
  timeout: Duration = .seconds(15), message: String = "Native wait timed out",
  _ condition: () -> Bool
) async throws {
  let deadline = ContinuousClock.now + timeout
  while !condition() {
    guard ContinuousClock.now < deadline else {
      throw AcceptanceError.failed(message)
    }
    try await Task.sleep(for: .milliseconds(50))
  }
}

private final class OwnedApplicationRegistration: NSWorkspace, @unchecked Sendable {
  private let identifier: String
  private let application: URL

  init(identifier: String, application: URL) {
    self.identifier = identifier
    self.application = application
    super.init()
  }

  override func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? {
    bundleIdentifier == identifier ? application : nil
  }

  override func urlsForApplications(withBundleIdentifier _: String) -> [URL] { [] }
}

@MainActor
func run() async throws {
  guard CommandLine.arguments.count == 3 else {
    throw AcceptanceError.failed("Expected fixture app and work directory")
  }
  let target = URL(fileURLWithPath: CommandLine.arguments[1])
  let work = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
  guard let bundle = Bundle(url: target)?.bundleIdentifier,
    bundle.hasPrefix("com.naviapps.desktop-applications.acceptance."),
    target.deletingLastPathComponent().standardizedFileURL == work.standardizedFileURL
  else {
    throw AcceptanceError.failed("Expected a uniquely owned fixture app inside its work root")
  }
  let selection =
    ProcessInfo.processInfo.environment["DESKTOP_APPLICATIONS_ACCEPTANCE_CASE"] ?? "all"
  try require(
    ["all", "opening-cancellation"].contains(selection),
    "Unknown native acceptance case: \(selection)")
  try await acceptOpeningCancellation(at: target, work: work, bundleIdentifier: bundle)
  if selection == "opening-cancellation" { return }
  let manager = ApplicationManager()
  defer {
    for application in NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
    where !application.isTerminated
      && application.bundleURL?.standardizedFileURL == target.standardizedFileURL
    {
      _ = application.forceTerminate()
    }
  }
  var events: [ApplicationEvent] = []
  let stream = manager.events()
  let observation = Task { @MainActor in
    for await event in stream where event.application.bundleIdentifier == bundle {
      events.append(event)
    }
  }
  defer { observation.cancel() }

  var filteredEvents: [ApplicationEvent] = []
  var filteredObservationFinished = false
  let filteredStream = manager.events(lifecycles: [.terminated])
  let filteredObservation = Task { @MainActor in
    defer { filteredObservationFinished = true }
    for await event in filteredStream where event.application.bundleIdentifier == bundle {
      filteredEvents.append(event)
    }
  }
  defer { filteredObservation.cancel() }
  var cancelledEventCount = 0

  for mode in ["accept", "refuse"] {
    let receipt = work.appendingPathComponent(mode + ".json")
    let policyCommand = work.appendingPathComponent("activation-policy")
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.arguments = [
      receipt.path, mode, String(ProcessInfo.processInfo.processIdentifier),
    ]
    if mode == "accept" { configuration.arguments.append(policyCommand.path) }
    configuration.createsNewApplicationInstance = true
    let launched: ApplicationRequestResult<ApplicationLaunchError>
    if mode == "accept" {
      launched = try await manager.openApplication(at: target, configuration: configuration)
    } else {
      let opening = ApplicationManagerDependencies.live().requestConfiguredApplicationOpening
      let registeredManager = ApplicationManager(
        workspace: OwnedApplicationRegistration(identifier: bundle, application: target),
        dependencies: ApplicationManagerDependencies(
          requestConfiguredApplicationOpening: { _, url, configuration, completion in
            opening(.shared, url, configuration, completion)
          }))
      launched = try await registeredManager.openRegisteredApplication(
        bundleIdentifier: " \(bundle)\n", configuration: configuration)
    }
    try require(launched == .requestAccepted, "Native launch was rejected")
    try await wait {
      FileManager.default.fileExists(atPath: receipt.path)
        && !manager.runningApplications(bundleIdentifier: bundle).isEmpty
    }
    let snapshot = manager.runningApplications(bundleIdentifier: bundle)[0]
    guard let owned = NSRunningApplication(processIdentifier: snapshot.processIdentifier),
      owned.bundleIdentifier == bundle,
      owned.bundleURL?.standardizedFileURL == target.standardizedFileURL
    else {
      throw AcceptanceError.failed("Expected the fixture-owned running application")
    }
    defer { if !owned.isTerminated { _ = owned.forceTerminate() } }
    try require(snapshot.identity.startTime != 0, "Native creation metadata unavailable")
    let instance = await Task.detached {
      RunningApplicationInstance.capture(processIdentifier: snapshot.processIdentifier)
    }.value
    guard let instance, instance.bundleIdentifier == bundle else {
      throw AcceptanceError.failed("Could not record the owned application off the main actor")
    }
    try await require(Task.detached { instance.isCurrent() }.value, "Owned application changed")
    let stale = ApplicationSnapshot(
      identity: ApplicationProcessIdentity(
        processID: snapshot.identity.processID, startTime: snapshot.identity.startTime + 1),
      identifier: snapshot.identifier)
    try require(
      manager.terminateApplication(stale) == .failed(.processIdentityMismatch),
      "Stale target accepted")
    try require(!owned.isTerminated, "Stale operation changed the owned process")
    try await wait(message: "Fixture did not finish launching visibly before hiding") {
      owned.isFinishedLaunching && !owned.isHidden
    }
    switch manager.hideApplication(snapshot) {
    case .requestAccepted:
      try await wait(message: "Owned application did not become hidden") { owned.isHidden }
    case .failed(.requestRejected):
      try require(!owned.isTerminated, "Owned application exited before the AppKit comparison")
      try require(!owned.hide(), "AppKit accepted the hide request the SDK rejected")
      try require(!owned.isHidden, "Rejected hide request changed the owned application")
      print("AppKit also refused to hide the owned application.")
    case .failed(let error):
      throw AcceptanceError.failed("Owned hide request failed: \(error)")
    }
    _ = manager.activateApplication(snapshot)
    if mode == "accept" {
      try await acceptRunningApplicationChanges(
        manager: manager, owned: owned, snapshot: snapshot, command: policyCommand, receipt: receipt
      )
    }
    let requested = manager.terminateApplication(snapshot)
    if mode == "accept" {
      try require(requested == .requestAccepted, "Graceful termination request rejected")
      try await wait { owned.isTerminated }
    } else {
      try await wait {
        guard let data = try? Data(contentsOf: receipt),
          let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return (record["closeRequests"] as? Int ?? 0) > 0
      }
      try require(!owned.isTerminated, "Graceful termination bypassed application refusal")
      try require(
        manager.terminateApplication(snapshot, mode: .forced) == .requestAccepted,
        "Owned force termination rejected")
      try await wait { owned.isTerminated }
    }
    try await require(
      !Task.detached { instance.isCurrent() }.value, "Terminated application passed revalidation")
    try await wait {
      events.contains {
        $0.application.processIdentifier == snapshot.processIdentifier && $0.lifecycle == .launched
      }
        && events.contains {
          $0.application.processIdentifier == snapshot.processIdentifier
            && $0.lifecycle == .terminated
        }
    }
    if mode == "accept" {
      func ownedLifecycles() -> [ApplicationEvent.Lifecycle] {
        filteredEvents.filter { $0.application.processIdentifier == snapshot.processIdentifier }
          .map(\.lifecycle)
      }
      try await wait(message: "Filtered observer did not receive the owned termination") {
        ownedLifecycles().contains(.terminated)
      }
      try require(
        ownedLifecycles() == [.terminated], "Filtered observer delivered another lifecycle")
      filteredObservation.cancel()
      try await wait(message: "Cancelled lifecycle observer did not finish") {
        filteredObservationFinished
      }
      cancelledEventCount = filteredEvents.count
    } else {
      try require(
        filteredEvents.count == cancelledEventCount,
        "Cancelled lifecycle observer delivered events for the next target")
    }
  }
  print(
    "Native macOS launch, lifecycle events, process identity, hide and owned termination passed."
  )
}

try await run()
