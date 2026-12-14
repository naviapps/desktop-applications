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

  package static func metadata(atPath path: [UInt8]) -> [String: String] {
    struct Request: Encodable {
      let kind = "metadata"
      let path: [UInt8]
    }
    return (try? NativeCore.query(5, Request(path: path))) ?? [:]
  }
}
