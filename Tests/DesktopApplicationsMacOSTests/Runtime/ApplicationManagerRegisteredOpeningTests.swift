import AppKit
import DesktopApplications
import XCTest

@testable import DesktopApplicationsMacOS

@MainActor
final class ApplicationManagerRegisteredOpeningTests: XCTestCase {
  private let identifier = "com.example.app"

  func testPreferredRegistrationEndsSearchOnAcceptanceOrRejection() async throws {
    let preferred = try temporaryApplicationBundleURL()
    let configuration = NSWorkspace.OpenConfiguration()
    for accepted in [true, false] {
      var requests: [URL] = []
      let manager = ApplicationManager(
        dependencies: ApplicationManagerDependencies(
          installedApplicationURL: { _, identifier in
            XCTAssertEqual(identifier, self.identifier)
            return preferred
          },
          installedApplicationURLs: { _, _ in
            XCTFail("A dispatched request must end the search")
            return []
          },
          requestConfiguredApplicationOpening: { _, url, received, completion in
            XCTAssertIdentical(received, configuration)
            requests.append(url)
            completion(accepted)
          }))

      let result = try await manager.openRegisteredApplication(
        bundleIdentifier: " \(identifier)\n", configuration: configuration)
      XCTAssertEqual(result, accepted ? .requestAccepted : .failed(.requestRejected))
      XCTAssertEqual(requests, [preferred])
    }
  }

  func testFallbackSkipsMissingStaleAndDuplicateRegistrationsInOrder() async throws {
    let directory = try temporaryFixtureDirectory()
    let missing = directory.appendingPathComponent("Missing.app")
    let alternateSpelling = URL(fileURLWithPath: directory.path + "/./Missing.app")
    XCTAssertEqual(missing.standardized, alternateSpelling.standardized)
    let stale = try temporaryApplicationBundleURL(bundleIdentifier: "com.example.App")
    let available = try temporaryApplicationBundleURL()
    let unneeded = try temporaryApplicationBundleURL()
    var lookups: [String] = []
    var validated: [URL] = []
    var requests: [URL] = []
    let manager = ApplicationManager(
      dependencies: ApplicationManagerDependencies(
        installedApplicationURL: { _, identifier in
          lookups.append(identifier)
          return missing
        },
        installedApplicationURLs: { _, identifier in
          lookups.append(identifier)
          return [alternateSpelling, stale, stale, available, unneeded]
        },
        requestConfiguredApplicationOpening: { _, url, _, completion in
          requests.append(url)
          completion(true)
        },
        pathIsDirectory: { url in
          validated.append(url)
          return ApplicationBundleResolver.pathIsDirectory(url)
        }))

    let result = try await manager.openRegisteredApplication(
      bundleIdentifier: identifier, configuration: NSWorkspace.OpenConfiguration())
    XCTAssertEqual(result, .requestAccepted)
    XCTAssertEqual(lookups, [identifier, identifier])
    XCTAssertEqual(validated, [missing, stale, available])
    XCTAssertEqual(requests, [available])
  }

  func testWithoutPreferredRegistrationKeepsTheFirstStaleFailureOrReportsNoRegistration()
    async throws
  {
    let stale = try temporaryApplicationBundleURL(bundleIdentifier: "com.example.wrong")
    let missing = try temporaryFixtureDirectory().appendingPathComponent("Missing.app")
    let available = try temporaryApplicationBundleURL()
    let candidates: [([URL], ApplicationRequestResult<ApplicationLaunchError>)] = [
      ([stale, missing, available], .requestAccepted),
      ([stale, missing], .failed(.invalidApplicationBundleURL)),
      ([missing, stale], .failed(.applicationBundleNotFound)),
      ([], .failed(.installedApplicationNotFound)),
    ]
    for (registrations, expected) in candidates {
      var requests: [URL] = []
      let manager = ApplicationManager(
        dependencies: ApplicationManagerDependencies(
          installedApplicationURLs: { _, _ in registrations },
          requestConfiguredApplicationOpening: { _, url, _, completion in
            requests.append(url)
            completion(true)
          }))
      let result = try await manager.openRegisteredApplication(
        bundleIdentifier: identifier, configuration: NSWorkspace.OpenConfiguration())
      XCTAssertEqual(result, expected)
      XCTAssertEqual(requests, expected == .requestAccepted ? [available] : [])
    }
  }

  func testCancellationAtEitherLookupSkipsAnyLaterLookupAndDispatch() async throws {
    let available = try temporaryApplicationBundleURL()
    for cancelsPreferred in [true, false] {
      var alternateLookups = 0
      let manager = ApplicationManager(
        dependencies: ApplicationManagerDependencies(
          installedApplicationURL: { _, _ in
            if cancelsPreferred { withUnsafeCurrentTask { $0?.cancel() } }
            return nil
          },
          installedApplicationURLs: { _, _ in
            alternateLookups += 1
            withUnsafeCurrentTask { $0?.cancel() }
            return [available]
          },
          requestConfiguredApplicationOpening: { _, _, _, completion in
            XCTFail("Cancelled lookup must not dispatch")
            completion(false)
          }))
      let task = Task { @MainActor in
        do {
          _ = try await manager.openRegisteredApplication(
            bundleIdentifier: identifier, configuration: NSWorkspace.OpenConfiguration())
          return false
        } catch {
          return true
        }
      }
      let cancelled = await task.value
      XCTAssertTrue(cancelled)
      XCTAssertEqual(alternateLookups, cancelsPreferred ? 0 : 1)
    }
  }
}
