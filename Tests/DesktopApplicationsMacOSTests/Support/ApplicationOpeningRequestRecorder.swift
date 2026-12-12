import AppKit
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationOpeningRequestRecorder {
  private let workspace = NSWorkspace()
  private let applicationURL: URL?
  private let result: Bool
  private let unexpectedOpenMessage: String?
  private var lookedUpWorkspace: NSWorkspace?
  private var lookedUpBundleIdentifier: String?
  private var requestedWorkspace: NSWorkspace?
  private var requestedURL: URL?
  private var requestedConfiguration: NSWorkspace.OpenConfiguration?

  init(
    applicationURL: URL? = nil,
    result: Bool = true,
    unexpectedOpenMessage: String? = nil
  ) {
    self.applicationURL = applicationURL
    self.result = result
    self.unexpectedOpenMessage = unexpectedOpenMessage
  }

  func runtimeRequestingOpening() -> ApplicationManager {
    ApplicationManager(
      workspace: workspace,
      dependencies: ApplicationManagerDependencies(
        installedApplicationURL: lookupInstalledApplicationURL,
        requestOpening: { workspace, url in
          self.recordOpeningRequest(workspace: workspace, url: url)
          return self.result
        }
      )
    )
  }

  func runtimeRequestingConfiguredApplicationOpening() -> ApplicationManager {
    ApplicationManager(
      workspace: workspace,
      dependencies: ApplicationManagerDependencies(
        installedApplicationURL: lookupInstalledApplicationURL,
        requestConfiguredApplicationOpening: { workspace, url, configuration, completion in
          self.recordOpeningRequest(workspace: workspace, url: url, configuration: configuration)
          completion(self.result)
        }
      )
    )
  }

  func assertLookedUp(
    _ expectedBundleIdentifier: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertIdentical(lookedUpWorkspace, workspace, file: file, line: line)
    XCTAssertEqual(lookedUpBundleIdentifier, expectedBundleIdentifier, file: file, line: line)
  }

  func assertRequestedOpening(
    _ expectedURL: URL,
    configuration expectedConfiguration: NSWorkspace.OpenConfiguration? = nil,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertIdentical(requestedWorkspace, workspace, file: file, line: line)
    XCTAssertEqual(requestedURL, expectedURL, file: file, line: line)
    XCTAssertIdentical(requestedConfiguration, expectedConfiguration, file: file, line: line)
  }

  private func lookupInstalledApplicationURL(
    workspace: NSWorkspace,
    bundleIdentifier: String
  ) -> URL? {
    lookedUpWorkspace = workspace
    lookedUpBundleIdentifier = bundleIdentifier
    return applicationURL
  }

  private func recordOpeningRequest(
    workspace: NSWorkspace,
    url: URL,
    configuration: NSWorkspace.OpenConfiguration? = nil
  ) {
    if let unexpectedOpenMessage {
      XCTFail(unexpectedOpenMessage)
    }
    requestedWorkspace = workspace
    requestedURL = url
    requestedConfiguration = configuration
  }
}
