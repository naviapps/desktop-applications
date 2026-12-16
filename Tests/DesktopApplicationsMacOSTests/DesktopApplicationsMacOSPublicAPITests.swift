import AppKit
import DesktopApplications
import DesktopApplicationsMacOS
import XCTest

final class DesktopApplicationsMacOSPublicAPITests: XCTestCase {
  func testDefaultSearchDirectoryOrder() {
    XCTAssertEqual(
      ApplicationManager.defaultSearchDirectories,
      [
        "/Applications", "/Applications/Utilities", "/System/Applications",
        "/System/Applications/Utilities", "/System/Library/CoreServices", "~/Applications",
      ])
  }

  @MainActor
  func testQueriesAndOpeningAreUsableWithoutTestableImport() async throws {
    let manager = ApplicationManager()
    XCTAssertNil(manager.runningApplication(processIdentifier: -1))
    XCTAssertTrue(manager.runningApplications(bundleIdentifier: " ").isEmpty)
    XCTAssertNil(manager.installedApplicationURL(bundleIdentifier: " "))
    let opening = try await manager.openRegisteredApplication(
      bundleIdentifier: " ", configuration: .init())
    XCTAssertEqual(opening, .failed(.invalidBundleIdentifier))
    let current = manager.currentApplication()
    if let current {
      XCTAssertEqual(current.processIdentifier, ProcessInfo.processInfo.processIdentifier)
    }
  }

  @MainActor
  func testSnapshotControlBridgesValidationFailures() {
    let manager = ApplicationManager()
    let invalidPID = ApplicationSnapshot(processIdentifier: -1)
    let terminated = ApplicationSnapshot(processIdentifier: .max, isTerminated: true)
    let blankIdentifier = ApplicationSnapshot(processIdentifier: .max, bundleIdentifier: " \t")

    XCTAssertEqual(
      manager.activateApplication(invalidPID, options: .activateAllWindows),
      .failed(.invalidProcessIdentifier))
    XCTAssertEqual(manager.hideApplication(terminated), .failed(.applicationTerminated))
    XCTAssertEqual(manager.terminateApplication(invalidPID), .failed(.invalidProcessIdentifier))
    XCTAssertEqual(
      manager.terminateApplication(blankIdentifier, mode: .forced),
      .failed(.invalidBundleIdentifier))
  }

  @MainActor
  func testNamedInstallationRejectsNULInsteadOfSelectingAnotherPath() throws {
    let files = FileManager.default
    let parent = try temporaryFixtureDirectory()
    let first = parent.appendingPathComponent("First", isDirectory: true)
    let next = parent.appendingPathComponent("Next", isDirectory: true)
    let name = "Owned.app"
    for directory in [first, next] {
      try files.createDirectory(
        at: directory.appendingPathComponent(name), withIntermediateDirectories: true)
    }

    let manager = ApplicationManager()
    let malformedDirectory = first.path + "\0"
    XCTAssertNil(
      manager.installedApplicationURL(named: name + "\0", searchDirectories: [first.path]))
    XCTAssertNil(
      manager.installedApplicationURL(named: name, searchDirectories: [malformedDirectory]))

    let found = manager.installedApplicationURL(
      named: name, searchDirectories: [malformedDirectory, next.path])
    XCTAssertEqual(found?.standardizedFileURL.path, next.appendingPathComponent(name).path)
  }
}
