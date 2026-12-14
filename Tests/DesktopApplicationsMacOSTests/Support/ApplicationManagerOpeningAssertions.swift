import AppKit
import DesktopApplications
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

func assertFailedOpeningOutcome(
  _ result: ApplicationRequestResult<ApplicationLaunchError>,
  _ expectedError: ApplicationLaunchError,
  _ message: @autoclosure () -> String = "",
  file: StaticString = #filePath,
  line: UInt = #line
) {
  switch result {
  case .requestAccepted:
    XCTFail("Expected failed opening outcome. \(message())", file: file, line: line)
  case .failed(let error):
    XCTAssertEqual(error, expectedError, message(), file: file, line: line)
  }
}

@MainActor
func assertOpeningApplicationValidationError(
  bundleIdentifier: String,
  _ expectedError: ApplicationLaunchError,
  file: StaticString = #filePath,
  line: UInt = #line
) async throws {
  let runtime = applicationRuntimeRejectingOpeningRequestDependencies(file: file, line: line)
  let result = try await runtime.openRegisteredApplication(
    bundleIdentifier: bundleIdentifier,
    configuration: NSWorkspace.OpenConfiguration()
  )
  assertFailedOpeningOutcome(result, expectedError, file: file, line: line)
}

@MainActor
func assertOpeningApplicationValidationError(
  at url: URL,
  _ expectedError: ApplicationLaunchError,
  message: String = "",
  file: StaticString = #filePath,
  line: UInt = #line
) async throws {
  let runtime = applicationRuntimeRejectingOpeningRequestDependencies(file: file, line: line)
  let result = try await runtime.openApplication(
    at: url,
    configuration: NSWorkspace.OpenConfiguration()
  )
  assertFailedOpeningOutcome(result, expectedError, message, file: file, line: line)
}

@MainActor
func applicationRuntimeRejectingOpeningRequestDependencies(
  file: StaticString = #filePath, line: UInt = #line
) -> ApplicationManager {
  ApplicationManager(
    dependencies: ApplicationManagerDependencies(
      installedApplicationURL: { _, _ in
        XCTFail("Invalid input should not perform an application lookup.", file: file, line: line)
        return nil
      },
      installedApplicationURLs: { _, _ in
        XCTFail("Invalid input should not perform an application lookup.", file: file, line: line)
        return []
      },
      requestConfiguredApplicationOpening: { _, _, _, completion in
        XCTFail("Invalid input should not dispatch an opening request.", file: file, line: line)
        completion(false)
      }
    )
  )
}
