import AppKit
import DesktopApplications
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
  }

  func testTildePathIsProbedOnceAndOpensTheSelectedCopy() async throws {
    let name = "Explicit-\(UUID().uuidString).app"
    let expanded = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(name)
    let fixture = try temporaryApplicationBundleURL()
    let executable = fixture.appendingPathComponent("Contents/MacOS/Example")
    var checked: [String] = []
    var opened: [String] = []
    let manager = ApplicationManager(
      dependencies: ApplicationManagerDependencies(
        installedApplicationURL: { _, _ in
          XCTFail("An explicit path must not consult application registrations.")
          return nil
        },
        requestConfiguredApplicationOpening: { _, url, config, completion in
          opened.append(url.path)
          XCTAssertTrue(config.activates)
          XCTAssertFalse(config.allowsRunningApplicationSubstitution)
          completion(true)
        },
        pathIsDirectory: { url in
          checked.append(url.path)
          return true
        },
        applicationBundleInfo: { _ in
          ApplicationBundleInfo(packageType: "APPL", executableURL: executable)
        }))

    let result = try await manager.launchApplication("~/\(name)")
    XCTAssertEqual(result, .requestAccepted)
    XCTAssertEqual(checked, [expanded.path])
    XCTAssertEqual(opened, [expanded.path])
  }

  func testPlainAndDottedTargetsTryThePreferredSourceFirst() async throws {
    let named = try temporaryApplicationBundleURL()
    let dotted = named.lastPathComponent
    let plain = named.deletingPathExtension().lastPathComponent
    let directory = named.deletingLastPathComponent()
    let registered = try temporaryApplicationBundleURL(bundleIdentifier: dotted)

    for (target, expected) in [(plain, named), (dotted, registered)] {
      var lookups: [String] = []
      var checked: [String] = []
      var opened: [String] = []
      let manager = ApplicationManager(
        dependencies: ApplicationManagerDependencies(
          installedApplicationURL: { _, identifier in
            lookups.append(identifier)
            return registered
          },
          requestConfiguredApplicationOpening: { _, url, config, completion in
            opened.append(url.path)
            XCTAssertTrue(config.activates)
            XCTAssertTrue(config.allowsRunningApplicationSubstitution)
            completion(true)
          },
          pathIsDirectory: { url in
            checked.append(url.path)
            return ApplicationBundleResolver.pathIsDirectory(url)
          }))

      let result = try await manager.launchApplication(target, searchDirectories: [directory.path])
      XCTAssertEqual(result, .requestAccepted)
      XCTAssertEqual(lookups, target == plain ? [] : [target])
      XCTAssertEqual(checked, [expected.path])
      XCTAssertEqual(opened, [expected.path])
    }
  }

  func testUnresolvedPreferredSourceFallsBackInEitherOrder() async throws {
    let named = try temporaryApplicationBundleURL()
    let plain = "Registered"
    let registered = try temporaryApplicationBundleURL(bundleIdentifier: plain)
    var lookedUp: [String] = []
    var opened: [String] = []
    let manager = ApplicationManager(
      dependencies: ApplicationManagerDependencies(
        installedApplicationURL: { _, identifier in
          lookedUp.append(identifier)
          return identifier == plain ? registered : nil
        },
        requestConfiguredApplicationOpening: { _, url, _, completion in
          opened.append(url.path)
          completion(true)
        }))

    let dotted = named.lastPathComponent
    let first = try await manager.launchApplication(
      dotted, searchDirectories: [named.deletingLastPathComponent().path])
    let second = try await manager.launchApplication(plain, searchDirectories: [])
    let absent = try await manager.launchApplication("missing.example", searchDirectories: [])
    XCTAssertEqual(first, .requestAccepted)
    XCTAssertEqual(second, .requestAccepted)
    XCTAssertEqual(absent, .failed(.unresolved))
    XCTAssertEqual(lookedUp, [dotted, plain, "missing.example"])
    XCTAssertEqual(opened, [named.path, registered.path])
  }

  func testStaleAndRejectedRegistrationsDontFallBackToTheName() async throws {
    let named = try temporaryApplicationBundleURL()
    let target = named.lastPathComponent
    let stale = try temporaryApplicationBundleURL()
    let registered = try temporaryApplicationBundleURL(bundleIdentifier: target)

    for (url, error) in [
      (stale, ApplicationLaunchError.invalidApplicationBundleURL),
      (registered, .requestRejected),
    ] {
      var requested: [String] = []
      let manager = ApplicationManager(
        dependencies: ApplicationManagerDependencies(
          installedApplicationURL: { _, _ in url },
          requestConfiguredApplicationOpening: { _, url, _, completion in
            requested.append(url.path)
            completion(false)
          }))

      let result = try await manager.launchApplication(
        target, searchDirectories: [named.deletingLastPathComponent().path])
      XCTAssertEqual(result, .failed(.registeredOpenFailed(error)))
      XCTAssertEqual(requested, error == .requestRejected ? [registered.path] : [])
    }
  }

  func testUnusableNamedApplicationDoesNotFallBackToRegistration() async throws {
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
