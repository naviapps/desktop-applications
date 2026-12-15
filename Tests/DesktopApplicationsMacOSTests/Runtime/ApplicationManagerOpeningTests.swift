import AppKit
import Darwin
import DesktopApplications
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationManagerOpeningTests: XCTestCase {

  func testOpenApplicationAtURLRequestsConfiguredApplicationOpening() async throws {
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

  func testExpectedIdentifierChecksReplacementAtTheSameURL() async throws {
    let url = try temporaryApplicationBundleURL()
    let configuration = NSWorkspace.OpenConfiguration()
    let recorder = ApplicationOpeningRequestRecorder()
    let runtime = recorder.runtimeRequestingConfiguredApplicationOpening()
    let result = try await runtime.openApplication(
      at: url, expectedBundleIdentifier: Self.bundleIdentifier, configuration: configuration)
    XCTAssertEqual(result, .requestAccepted)
    recorder.assertRequestedOpening(url, configuration: configuration)

    let plist = url.appendingPathComponent("Contents/Info.plist")
    for replacement in ["com.example.replacement", "Com.Example.App", " com.example.app "] {
      try writeApplicationFixtureInfo(
        ["CFBundleExecutable": "Example"], bundleIdentifier: replacement, to: plist,
        options: .atomic)
      try await assertRejectsExpectedIdentifier(at: url)
    }
  }

  func testExpectedIdentifierUsesMacOSSpecificMetadata() async throws {
    let platformIdentifier = "com.example.platform"
    let url = try temporaryApplicationBundleURL(macOSBundleIdentifier: platformIdentifier)
    try await assertRejectsExpectedIdentifier(at: url)

    let configuration = NSWorkspace.OpenConfiguration()
    let recorder = ApplicationOpeningRequestRecorder()
    let runtime = recorder.runtimeRequestingConfiguredApplicationOpening()
    let result = try await runtime.openApplication(
      at: url, expectedBundleIdentifier: platformIdentifier, configuration: configuration)
    XCTAssertEqual(result, .requestAccepted)
    recorder.assertRequestedOpening(url, configuration: configuration)
  }

  func testExpectedIdentifierDoesNotDependOnCanonicalUnicodeSpelling() async throws {
    let url = try temporaryApplicationBundleURL(bundleIdentifier: "com.example.café")
    let recorder = ApplicationOpeningRequestRecorder()
    let runtime = recorder.runtimeRequestingConfiguredApplicationOpening()
    let configuration = NSWorkspace.OpenConfiguration()
    let result = try await runtime.openApplication(
      at: url, expectedBundleIdentifier: "com.example.cafe\u{301}", configuration: configuration)
    XCTAssertEqual(result, .requestAccepted)
    recorder.assertRequestedOpening(url, configuration: configuration)
  }

  func testExpectedIdentifierFollowsRegularPlistLink() async throws {
    let url = try temporaryApplicationBundleURL()
    let plist = url.appendingPathComponent("Contents/Info.plist")
    let target = plist.deletingLastPathComponent().appendingPathComponent("AppInfo.plist")
    try FileManager.default.moveItem(at: plist, to: target)
    try FileManager.default.createSymbolicLink(
      atPath: plist.path, withDestinationPath: target.lastPathComponent)

    let configuration = NSWorkspace.OpenConfiguration()
    let recorder = ApplicationOpeningRequestRecorder()
    let runtime = recorder.runtimeRequestingConfiguredApplicationOpening()
    let result = try await runtime.openApplication(
      at: url, expectedBundleIdentifier: Self.bundleIdentifier, configuration: configuration)
    XCTAssertEqual(result, .requestAccepted)
    recorder.assertRequestedOpening(url, configuration: configuration)
  }

  func testExpectedIdentifierRejectsMissingOversizedAndNonregularMetadata() async throws {
    let missing = try temporaryApplicationBundleURL(bundleIdentifier: nil)
    try await assertRejectsExpectedIdentifier(at: missing)

    let url = try temporaryApplicationBundleURL()
    // Populate the Foundation bundle cache before replacing the metadata.
    let bundle = try XCTUnwrap(Bundle(url: url))
    XCTAssertEqual(bundle.bundleIdentifier, Self.bundleIdentifier)
    let plist = url.appendingPathComponent("Contents/Info.plist")
    let handle = try FileHandle(forWritingTo: plist)
    try handle.truncate(atOffset: 4 * 1024 * 1024 + 1)
    try handle.close()
    try await assertRejectsExpectedIdentifier(at: url)

    try FileManager.default.removeItem(at: plist)
    XCTAssertEqual(plist.path.withCString { mkfifo($0, 0o600) }, 0)
    try await assertRejectsExpectedIdentifier(at: url)
  }

  private func assertRejectsExpectedIdentifier(at url: URL) async throws {
    let runtime = ApplicationManager(
      dependencies: ApplicationManagerDependencies(
        requestConfiguredApplicationOpening: { _, _, _, completion in
          XCTFail("An unverified bundle identifier should prevent dispatch.")
          completion(false)
        }
      ))
    let result = try await runtime.openApplication(
      at: url, expectedBundleIdentifier: Self.bundleIdentifier, configuration: .init())
    assertFailedOpeningOutcome(result, .invalidApplicationBundleURL)
  }

  func testOpenApplicationAtURLReportsRequestRejection() async throws {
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
}
