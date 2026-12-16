import AppKit
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationManagerRegisteredOpeningTests: XCTestCase {
  func testRegisteredOpeningPassesTheCallerConfigurationToDispatch() async throws {
    let identifier = "com.example.app"
    let application = try temporaryApplicationBundleURL(bundleIdentifier: identifier)
    let workspace = OpeningRegistrationWorkspace(
      bundleIdentifier: identifier, application: application)
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.allowsRunningApplicationSubstitution = false
    configuration.arguments = ["--fixture"]

    for accepted in [true, false] {
      var requests: [URL] = []
      let manager = ApplicationManager(
        workspace: workspace,
        dependencies: ApplicationManagerDependencies(
          requestConfiguredApplicationOpening: { receivedWorkspace, url, received, completion in
            XCTAssertIdentical(receivedWorkspace, workspace)
            XCTAssertIdentical(received, configuration)
            XCTAssertFalse(received.activates)
            XCTAssertFalse(received.allowsRunningApplicationSubstitution)
            XCTAssertEqual(received.arguments, ["--fixture"])
            requests.append(url)
            completion(accepted)
          }))

      let result = try await manager.openRegisteredApplication(
        bundleIdentifier: " \(identifier)\n", configuration: configuration)
      XCTAssertEqual(result, accepted ? .requestAccepted : .failed(.requestRejected))
      XCTAssertEqual(requests, [application])
    }
  }

  func testRegisteredOpeningReportsMissingRegistration() async throws {
    let workspace = OpeningRegistrationWorkspace(
      bundleIdentifier: "com.example.app", application: nil)
    let manager = ApplicationManager(
      workspace: workspace,
      dependencies: ApplicationManagerDependencies(
        requestConfiguredApplicationOpening: { _, _, _, completion in
          XCTFail("Expected no opening request.")
          completion(false)
        }))
    let result = try await manager.openRegisteredApplication(
      bundleIdentifier: "com.example.app", configuration: .init())
    XCTAssertEqual(result, .failed(.installedApplicationNotFound))
  }
}

private final class OpeningRegistrationWorkspace: NSWorkspace, @unchecked Sendable {
  let bundleIdentifier: String
  let application: URL?

  init(bundleIdentifier: String, application: URL?) {
    self.bundleIdentifier = bundleIdentifier
    self.application = application
    super.init()
  }

  override func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? {
    bundleIdentifier == self.bundleIdentifier ? application : nil
  }

  override func urlsForApplications(withBundleIdentifier _: String) -> [URL] {
    []
  }
}
