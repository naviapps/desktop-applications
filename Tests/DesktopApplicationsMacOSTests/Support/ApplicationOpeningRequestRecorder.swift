import AppKit
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationOpeningRequestRecorder {
  private let workspace = NSWorkspace()
  private let result: Bool
  private var requestedWorkspace: NSWorkspace?
  private var requestedURL: URL?
  private var requestedConfiguration: NSWorkspace.OpenConfiguration?

  init(result: Bool = true) {
    self.result = result
  }

  func runtimeRequestingConfiguredApplicationOpening() -> ApplicationManager {
    ApplicationManager(
      workspace: workspace,
      dependencies: ApplicationManagerDependencies(
        requestConfiguredApplicationOpening: { workspace, url, configuration, completion in
          self.recordOpeningRequest(workspace: workspace, url: url, configuration: configuration)
          completion(self.result)
        }
      )
    )
  }

  func assertRequestedOpening(
    _ expectedURL: URL,
    configuration expectedConfiguration: NSWorkspace.OpenConfiguration,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertIdentical(requestedWorkspace, workspace, file: file, line: line)
    XCTAssertEqual(requestedURL, expectedURL, file: file, line: line)
    XCTAssertIdentical(requestedConfiguration, expectedConfiguration, file: file, line: line)
  }

  private func recordOpeningRequest(
    workspace: NSWorkspace,
    url: URL,
    configuration: NSWorkspace.OpenConfiguration
  ) {
    requestedWorkspace = workspace
    requestedURL = url
    requestedConfiguration = configuration
  }
}
