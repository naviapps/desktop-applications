import CDesktopApplications
import Darwin
import Foundation

package enum ApplicationBundlePolicy {
  package struct LaunchPlan: Decodable, Sendable {
    package enum Kind: String, Decodable, Sendable {
      case invalidPath, explicitPath, search
    }

    package enum Lookup: String, Decodable, Sendable {
      case registered, named
    }

    package let kind: Kind
    package let order: [Lookup]
    package let bundleFileName: String?
  }

  package struct RegistrationFailure: Decodable, Sendable {
    package let tryAnotherRegistration: Bool
    package let tryInstalledName: Bool
  }

  package static func launchPlan(for target: String) -> LaunchPlan? {
    struct Request: Encodable {
      let kind = "launch"
      let target: String
    }
    return try? NativeCore.query(5, Request(target: target))
  }

  package static func registrationFailure(
    _ error: ApplicationLaunchError
  ) -> RegistrationFailure {
    struct Request: Encodable {
      let kind = "registrationFailure"
      let error: String
    }
    return
      (try? NativeCore.query(5, Request(error: error.rawValue)))
      ?? RegistrationFailure(tryAnotherRegistration: false, tryInstalledName: false)
  }

  package static func displayName(from candidates: [String?]) -> String? {
    struct Request: Encodable {
      let kind = "displayName"
      let candidates: [String?]
    }
    return try? NativeCore.query(5, Request(candidates: candidates))
  }

  package static func metadata(atPath path: [UInt8], installed: Bool) -> [String: String] {
    struct Request: Encodable {
      let kind = "metadata"
      let path: [UInt8]
      let installed: Bool
    }
    return (try? NativeCore.query(5, Request(path: path, installed: installed))) ?? [:]
  }

  package static func canOpenBundle(_ url: URL, expectedIdentifier: String?) -> Bool {
    guard url.isFileURL, desktop_applications_abi_version() == DESKTOP_APPLICATIONS_ABI_VERSION
    else { return false }
    return url.withUnsafeFileSystemRepresentation { path in
      guard let path else { return false }
      let bytes = UnsafeRawPointer(path).assumingMemoryBound(to: UInt8.self)
      let length = strlen(path)
      guard let expectedIdentifier else {
        return desktop_applications_bundle_can_open(bytes, length, nil) == 1
      }
      var identifier = expectedIdentifier
      return identifier.withUTF8 { text in
        var expected = DesktopApplicationsResourceText(
          data: text.baseAddress, length: text.count)
        return desktop_applications_bundle_can_open(bytes, length, &expected) == 1
      }
    }
  }

  package struct ResourceProbe: Decodable, Sendable {
    package let revision: String
    package let info: [String: String]?

    package init(revision: String, info: [String: String]? = nil) {
      self.revision = revision
      self.info = info
    }
  }

  package static func resourceProbe(atPath path: [UInt8], includeIcon: Bool) -> ResourceProbe? {
    struct Request: Encodable {
      let kind = "resourceProbe"
      let path: [UInt8]
      let includeIcon: Bool
    }
    return try? NativeCore.query(5, Request(path: path, includeIcon: includeIcon))
  }
}
