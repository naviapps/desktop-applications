import AppKit
import DesktopApplications
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationManagerOpeningValidationTests: XCTestCase {

  func testValidatesBundleIdentifierInputs() async throws {
    try await assertOpeningApplicationValidationError(
      bundleIdentifier: Self.blankBundleIdentifier,
      .invalidBundleIdentifier
    )
  }

  func testValidatesApplicationBundleURLInputs() async throws {
    for scenario in InvalidApplicationBundleURLScenario.allCases {
      let url = try scenario.makeURL(for: self)

      try await assertOpeningApplicationValidationError(
        at: url,
        scenario.expectedError,
        message: scenario.name
      )
    }
  }

  func testValidatesResolvedApplicationBundleURLInputs() async throws {
    for scenario in InvalidApplicationBundleURLScenario.allCases {
      let url = try scenario.makeURL(for: self)

      try await assertOpeningResolvedApplicationValidationError(
        url,
        scenario.expectedError,
        bundleIdentifier: Self.bundleIdentifier,
        message: scenario.name
      )
    }
  }

  private static let blankBundleIdentifier = "   "
  private static let bundleIdentifier = "com.example.app"

}

private enum InvalidApplicationBundleURLScenario: CaseIterable {
  case remoteURL
  case missingLowercaseApp
  case missingUppercaseApp
  case applicationFile
  case nonApplicationDirectory
  case emptyApplicationDirectory
  case nonApplicationBundle
  case missingExecutableBundle
  case directoryExecutableBundle
  case nonExecutableBundle

  var name: String {
    switch self {
    case .remoteURL:
      "remote URL"
    case .missingLowercaseApp:
      "missing .app"
    case .missingUppercaseApp:
      "missing .APP"
    case .applicationFile:
      ".app file"
    case .nonApplicationDirectory:
      "non-.app directory"
    case .emptyApplicationDirectory:
      "empty .app directory"
    case .nonApplicationBundle:
      "non-APPL bundle"
    case .missingExecutableBundle:
      "bundle without executable"
    case .directoryExecutableBundle:
      "bundle with directory executable"
    case .nonExecutableBundle:
      "bundle with non-executable file"
    }
  }

  var expectedError: ApplicationLaunchError {
    switch self {
    case .missingLowercaseApp, .missingUppercaseApp:
      .applicationBundleNotFound
    case .remoteURL,
      .applicationFile,
      .nonApplicationDirectory,
      .emptyApplicationDirectory,
      .nonApplicationBundle,
      .missingExecutableBundle,
      .directoryExecutableBundle,
      .nonExecutableBundle:
      .invalidApplicationBundleURL
    }
  }

  func makeURL(for test: XCTestCase) throws -> URL {
    switch self {
    case .remoteURL:
      return try XCTUnwrap(URL(string: "https://example.com"))
    case .missingLowercaseApp:
      return try test.temporaryFixtureDirectory().appendingPathComponent("missing.app")
    case .missingUppercaseApp:
      return try test.temporaryFixtureDirectory().appendingPathComponent("missing.APP")
    case .applicationFile:
      return try test.temporaryFileURL(pathExtension: "app")
    case .nonApplicationDirectory:
      return try test.temporaryFixtureDirectory()
    case .emptyApplicationDirectory:
      return try test.temporaryFixtureDirectory(pathExtension: "app")
    case .nonApplicationBundle:
      return try test.temporaryApplicationBundleURL(packageType: "BNDL")
    case .missingExecutableBundle:
      return try test.temporaryApplicationBundleURL(executableKind: .missing)
    case .directoryExecutableBundle:
      return try test.temporaryApplicationBundleURL(executableKind: .directory)
    case .nonExecutableBundle:
      return try test.temporaryApplicationBundleURL(executableKind: .nonExecutableFile)
    }
  }
}
