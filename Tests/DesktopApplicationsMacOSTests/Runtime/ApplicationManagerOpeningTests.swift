import AppKit
import DesktopApplications
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationManagerOpeningTests: XCTestCase {

  func testOpenApplicationByBundleIdentifierMatchesDifferentCaseAfterTrimming() throws {
    let applicationURL = try temporaryApplicationBundleURL(bundleIdentifier: "Com.Example.App")
    let recorder = ApplicationOpeningRequestRecorder(applicationURL: applicationURL)
    let runtime = recorder.runtimeRequestingOpening()

    XCTAssertEqual(
      runtime.openApplication(bundleIdentifier: Self.paddedBundleIdentifier),
      .requestAccepted
    )
    recorder.assertLookedUp(Self.bundleIdentifier)
    recorder.assertRequestedOpening(applicationURL)
  }

  func testOpenApplicationByBundleIdentifierValidatesResolvedURL() throws {
    let fileURL = try temporaryFileURL()
    let runtime = ApplicationOpeningRequestRecorder(
      applicationURL: fileURL,
      unexpectedOpenMessage: "Invalid resolved application URL should not request opening."
    ).runtimeRequestingOpening()

    assertFailedOpeningOutcome(
      runtime.openApplication(bundleIdentifier: Self.invalidBundleIdentifier),
      .invalidApplicationBundleURL
    )
  }

  func testOpenApplicationByBundleIdentifierReportsMissingApplication() {
    let runtime = ApplicationOpeningRequestRecorder(
      applicationURL: nil,
      unexpectedOpenMessage: "Missing bundle identifier lookup should not request URL opening."
    ).runtimeRequestingOpening()

    assertFailedOpeningOutcome(
      runtime.openApplication(bundleIdentifier: Self.missingBundleIdentifier),
      .installedApplicationNotFound
    )
  }

  func testOpenApplicationByBundleIdentifierRejectsDifferentBundleAtRegisteredURL() async throws {
    let applicationURL = try temporaryApplicationBundleURL()

    // The fixture is a valid APPL declaring "com.example.app"; the lookup is stale.
    try await assertOpeningResolvedApplicationValidationError(
      applicationURL, .installedApplicationNotFound, bundleIdentifier: Self.missingBundleIdentifier)
  }

  func testOpenApplicationByBundleIdentifierKeepsValidLookupWithUnavailableIdentity() throws {
    let applicationURL = try temporaryApplicationBundleURL(bundleIdentifier: nil)

    let recorder = ApplicationOpeningRequestRecorder(applicationURL: applicationURL)
    let runtime = recorder.runtimeRequestingOpening()
    XCTAssertEqual(
      runtime.openApplication(bundleIdentifier: Self.bundleIdentifier), .requestAccepted)
    recorder.assertRequestedOpening(applicationURL)
  }

  func testOpenApplicationByBundleIdentifierPrefersMacOSSpecificMetadata() async throws {
    let platformIdentifier = "com.example.platform"
    let applicationURL = try temporaryApplicationBundleURL(
      macOSBundleIdentifier: platformIdentifier)

    try await assertOpeningResolvedApplicationValidationError(
      applicationURL, .installedApplicationNotFound)

    let recorder = ApplicationOpeningRequestRecorder(applicationURL: applicationURL)
    let runtime = recorder.runtimeRequestingOpening()
    XCTAssertEqual(runtime.openApplication(bundleIdentifier: platformIdentifier), .requestAccepted)
    recorder.assertRequestedOpening(applicationURL)
  }

  func testOpenApplicationByBundleIdentifierReportsRequestRejection() throws {
    let applicationURL = try temporaryApplicationBundleURL()
    let runtime = ApplicationOpeningRequestRecorder(
      applicationURL: applicationURL,
      result: false
    ).runtimeRequestingOpening()

    assertFailedOpeningOutcome(
      runtime.openApplication(bundleIdentifier: Self.bundleIdentifier),
      .requestRejected
    )
  }

  func testOpenApplicationAtURLRequestsApplicationOpening() throws {
    let applicationDirectory = try temporaryApplicationBundleURL()

    let recorder = ApplicationOpeningRequestRecorder()
    let runtime = recorder.runtimeRequestingOpening()

    XCTAssertEqual(runtime.openApplication(at: applicationDirectory), .requestAccepted)
    recorder.assertRequestedOpening(applicationDirectory)
  }

  func testOpenApplicationAtURLReportsRequestRejection() throws {
    let applicationDirectory = try temporaryApplicationBundleURL()

    let runtime = ApplicationOpeningRequestRecorder(result: false)
      .runtimeRequestingOpening()

    assertFailedOpeningOutcome(
      runtime.openApplication(at: applicationDirectory),
      .requestRejected
    )
  }

  func testAsyncOpenApplicationByBundleIdentifierMatchesDifferentCaseAfterTrimming() async throws {
    let applicationURL = try temporaryApplicationBundleURL(bundleIdentifier: "Com.Example.App")
    let configuration = NSWorkspace.OpenConfiguration()
    let recorder = ApplicationOpeningRequestRecorder(applicationURL: applicationURL)
    let runtime = recorder.runtimeRequestingConfiguredApplicationOpening()

    let result = try await runtime.openApplication(
      bundleIdentifier: Self.paddedBundleIdentifier,
      configuration: configuration
    )

    XCTAssertEqual(result, .requestAccepted)
    recorder.assertLookedUp(Self.bundleIdentifier)
    recorder.assertRequestedOpening(applicationURL, configuration: configuration)
  }

  func testAsyncOpenApplicationByBundleIdentifierValidatesResolvedURL()
    async throws
  {
    let fileURL = try temporaryFileURL()
    let runtime = ApplicationOpeningRequestRecorder(
      applicationURL: fileURL,
      unexpectedOpenMessage: "Invalid resolved application URL should not request opening."
    ).runtimeRequestingConfiguredApplicationOpening()

    let result = try await runtime.openApplication(
      bundleIdentifier: Self.invalidBundleIdentifier,
      configuration: NSWorkspace.OpenConfiguration()
    )

    assertFailedOpeningOutcome(result, .invalidApplicationBundleURL)
  }

  func testAsyncOpenApplicationByBundleIdentifierReportsMissingApplication()
    async throws
  {
    let runtime = ApplicationOpeningRequestRecorder(
      applicationURL: nil,
      unexpectedOpenMessage: "Missing bundle identifier lookup should not request URL opening."
    ).runtimeRequestingConfiguredApplicationOpening()

    let result = try await runtime.openApplication(
      bundleIdentifier: Self.missingBundleIdentifier,
      configuration: NSWorkspace.OpenConfiguration()
    )

    assertFailedOpeningOutcome(result, .installedApplicationNotFound)
  }

  func testAsyncOpenApplicationByBundleIdentifierReportsRequestRejection()
    async throws
  {
    let applicationURL = try temporaryApplicationBundleURL()
    let runtime = ApplicationOpeningRequestRecorder(
      applicationURL: applicationURL,
      result: false
    ).runtimeRequestingConfiguredApplicationOpening()

    let result = try await runtime.openApplication(
      bundleIdentifier: Self.bundleIdentifier,
      configuration: NSWorkspace.OpenConfiguration()
    )

    assertFailedOpeningOutcome(result, .requestRejected)
  }

  func testAsyncOpenApplicationAtURLRequestsConfiguredApplicationOpening() async throws {
    let applicationDirectory = try temporaryApplicationBundleURL()

    let configuration = NSWorkspace.OpenConfiguration()
    let recorder = ApplicationOpeningRequestRecorder()
    let runtime = recorder.runtimeRequestingConfiguredApplicationOpening()

    let result = try await runtime.openApplication(
      at: applicationDirectory,
      configuration: configuration
    )

    XCTAssertEqual(result, .requestAccepted)
    recorder.assertRequestedOpening(applicationDirectory, configuration: configuration)
  }

  func testAsyncOpenApplicationAtURLReportsRequestRejection() async throws {
    let applicationDirectory = try temporaryApplicationBundleURL()
    let runtime = ApplicationOpeningRequestRecorder(result: false)
      .runtimeRequestingConfiguredApplicationOpening()

    let result = try await runtime.openApplication(
      at: applicationDirectory,
      configuration: NSWorkspace.OpenConfiguration()
    )

    assertFailedOpeningOutcome(result, .requestRejected)
  }

  private static let bundleIdentifier = "com.example.app"
  private static let invalidBundleIdentifier = "com.example.invalid"
  private static let missingBundleIdentifier = "com.example.missing"
  private static let paddedBundleIdentifier = " \(bundleIdentifier)\n"

}
