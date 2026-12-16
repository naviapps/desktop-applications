import DesktopApplications
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationManagerTargetLaunchTests: XCTestCase {
  func testExplicitPathsDistinguishMissingNonAppAndUnusableBundles() async throws {
    let directory = try temporaryFixtureDirectory()
    let missing = directory.appendingPathComponent("Missing.txt")
    let regularFile = try temporaryFileURL(pathExtension: "app")
    let unusable = try temporaryApplicationBundleURL(executableKind: .missing)
    let manager = applicationRuntimeRejectingOpeningRequestDependencies()
    let cases: [(URL, ApplicationTargetLaunchError)] = [
      (missing, .pathNotFound),
      (directory, .invalidPath),
      (regularFile, .invalidPath),
      (unusable, .pathOpenFailed(.invalidApplicationBundleURL)),
    ]

    for (url, expected) in cases {
      let result = try await manager.launchApplication(url.path)
      XCTAssertEqual(result, .failed(expected), url.path)
    }

    let malformed = try await manager.launchApplication(directory.path + "/Invalid\0.app")
    XCTAssertEqual(malformed, .failed(.invalidPath))
  }

  func testExplicitPathOpensTheSelectedCopyWithoutSubstitution() async throws {
    let application = try temporaryApplicationBundleURL()
    var requests: [String] = []
    let manager = ApplicationManager(
      dependencies: ApplicationManagerDependencies(
        requestConfiguredApplicationOpening: { _, url, configuration, completion in
          requests.append(url.path)
          XCTAssertTrue(configuration.activates)
          XCTAssertFalse(configuration.allowsRunningApplicationSubstitution)
          completion(true)
        }))

    let result = try await manager.launchApplication(application.path)
    XCTAssertEqual(result, .requestAccepted)
    XCTAssertEqual(requests, [application.path])
  }

  func testPlainNameAndDottedFallbackOpenWithSubstitution() async throws {
    let application = try temporaryApplicationBundleURL()
    let directory = application.deletingLastPathComponent()
    let plainName = application.deletingPathExtension().lastPathComponent
    let dottedName = application.lastPathComponent
    var requests: [String] = []
    let manager = ApplicationManager(
      dependencies: ApplicationManagerDependencies(
        requestConfiguredApplicationOpening: { _, url, configuration, completion in
          requests.append(url.path)
          XCTAssertTrue(configuration.activates)
          XCTAssertTrue(configuration.allowsRunningApplicationSubstitution)
          completion(true)
        }))

    for target in [plainName, dottedName] {
      let result = try await manager.launchApplication(target, searchDirectories: [directory.path])
      XCTAssertEqual(result, .requestAccepted)
    }
    XCTAssertEqual(requests, [application.path, application.path])
  }

  func testMissingTargetIsUnresolved() async throws {
    let name = "com.example.missing.\(UUID().uuidString)"
    let manager = applicationRuntimeRejectingOpeningRequestDependencies()
    let result = try await manager.launchApplication(name, searchDirectories: [])
    XCTAssertEqual(result, .failed(.unresolved))
  }

  func testNamedApplicationReportsRequestRejection() async throws {
    let application = try temporaryApplicationBundleURL()
    let manager = ApplicationOpeningRequestRecorder(result: false)
      .runtimeRequestingConfiguredApplicationOpening()
    let result = try await manager.launchApplication(
      application.deletingPathExtension().lastPathComponent,
      searchDirectories: [application.deletingLastPathComponent().path])
    XCTAssertEqual(result, .failed(.namedOpenFailed(.requestRejected)))
  }

  func testUnusableNamedApplicationReportsValidationFailure() async throws {
    let named = try temporaryApplicationBundleURL(executableKind: .missing)
    let manager = applicationRuntimeRejectingOpeningRequestDependencies()
    let result = try await manager.launchApplication(
      named.deletingPathExtension().lastPathComponent,
      searchDirectories: [named.deletingLastPathComponent().path])

    XCTAssertEqual(result, .failed(.namedOpenFailed(.invalidApplicationBundleURL)))
  }

  func testCancellationBeforeReturningAnOpeningRejectionTakesPrecedence() async throws {
    let app = try temporaryApplicationBundleURL()
    let started = expectation(description: "application opening dispatched")
    var callback: (@Sendable (Bool) -> Void)?
    let manager = ApplicationManager(
      dependencies: ApplicationManagerDependencies(
        requestConfiguredApplicationOpening: { _, _, _, completion in
          callback = completion
          started.fulfill()
        }))
    let task = Task { @MainActor in
      try await manager.launchApplication(app.path)
    }
    defer { task.cancel() }
    await fulfillment(of: [started], timeout: 2)
    let reject = try XCTUnwrap(callback)
    reject(false)
    task.cancel()

    switch await task.result {
    case .success(let result): XCTFail("A cancelled launch returned \(result).")
    case .failure(let error): XCTAssertTrue(error is CancellationError)
    }
  }
}
