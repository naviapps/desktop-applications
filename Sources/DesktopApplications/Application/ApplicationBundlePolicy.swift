import CDesktopApplications
import Darwin
import Foundation

package enum ApplicationBundlePolicy {
  package struct LaunchPlan: Sendable {
    package enum Kind: Sendable {
      case invalidPath, explicitPath, search
    }

    package enum Lookup: Sendable {
      case registered, named
    }

    package let kind: Kind
    package let order: [Lookup]
    package let bundleFileName: String?
  }

  package struct RegistrationFailure: Sendable {
    package let tryAnotherRegistration: Bool
    package let tryInstalledName: Bool
  }

  package static func launchPlan(for target: String) -> LaunchPlan? {
    guard NativeCore.isCompatible else { return nil }
    var plan: LaunchPlan?
    withUnsafeMutablePointer(to: &plan) { output in
      withNativeText(target) { text in
        desktop_applications_bundle_launch_plan(text, output) { context, kind, fileName in
          let result: LaunchPlan
          switch kind {
          case DesktopApplicationsBundleLaunchKind_InvalidPath:
            result = LaunchPlan(kind: .invalidPath, order: [], bundleFileName: nil)
          case DesktopApplicationsBundleLaunchKind_ExplicitPath:
            result = LaunchPlan(kind: .explicitPath, order: [], bundleFileName: nil)
          case DesktopApplicationsBundleLaunchKind_RegisteredFirst:
            result = LaunchPlan(
              kind: .search, order: [.registered, .named],
              bundleFileName: ApplicationBundlePolicy.copyText(fileName))
          case DesktopApplicationsBundleLaunchKind_NamedFirst:
            result = LaunchPlan(
              kind: .search, order: [.named, .registered],
              bundleFileName: ApplicationBundlePolicy.copyText(fileName))
          default:
            return
          }
          context?.assumingMemoryBound(to: LaunchPlan?.self).pointee = result
        }
      }
    }
    return plan
  }

  package static func registrationFailure(
    _ error: ApplicationLaunchError
  ) -> RegistrationFailure {
    guard NativeCore.isCompatible else {
      return RegistrationFailure(tryAnotherRegistration: false, tryInstalledName: false)
    }
    let result = withNativeText(error.rawValue, desktop_applications_bundle_registration_fallback)
    return RegistrationFailure(
      tryAnotherRegistration: result.try_another_registration == 1,
      tryInstalledName: result.try_installed_name == 1)
  }

  package static func displayName(from candidates: [String?]) -> String? {
    guard NativeCore.isCompatible else { return nil }
    for case let candidate? in candidates {
      if withNativeText(candidate, desktop_applications_bundle_name_is_usable) == 1 {
        return candidate
      }
    }
    return nil
  }

  package struct InstalledInfo: Sendable {
    package let bundleIdentifier: String?
    package let displayName: String?

    package init(bundleIdentifier: String? = nil, displayName: String? = nil) {
      self.bundleIdentifier = bundleIdentifier
      self.displayName = displayName
    }
  }

  package static func installedInfo(at url: URL, localizedInfoURL: URL?) -> InstalledInfo {
    withBundlePath(url) { path in
      func read(_ localization: DesktopApplicationsResourceText) -> InstalledInfo {
        var info = InstalledInfo()
        withUnsafeMutablePointer(to: &info) { output in
          desktop_applications_bundle_installed_name(path, localization, output) {
            context, identifier, name in
            context?.assumingMemoryBound(to: InstalledInfo.self).pointee = InstalledInfo(
              bundleIdentifier: ApplicationBundlePolicy.copyText(identifier),
              displayName: ApplicationBundlePolicy.copyText(name))
          }
        }
        return info
      }
      if let localizedInfoURL, let info = withBundlePath(localizedInfoURL, read) {
        return info
      }
      return read(DesktopApplicationsResourceText(data: nil, length: 0))
    } ?? InstalledInfo()
  }

  package static func canOpenBundle(_ url: URL, expectedIdentifier: String?) -> Bool {
    withBundlePath(url) { path in
      guard let expectedIdentifier else {
        return desktop_applications_bundle_can_open(path.data, path.length, nil) == 1
      }
      return withNativeText(expectedIdentifier) { text in
        var expected = text
        return desktop_applications_bundle_can_open(path.data, path.length, &expected) == 1
      }
    } ?? false
  }

  package struct ResourceProbe: Sendable {
    package let revision: String
    package let rawBundleIdentifier: String?

    package init(revision: String, rawBundleIdentifier: String? = nil) {
      self.revision = revision
      self.rawBundleIdentifier = rawBundleIdentifier
    }
  }

  package static func resourceProbe(at url: URL, includeIcon: Bool) -> ResourceProbe? {
    withBundlePath(url) { path -> ResourceProbe? in
      var probe: ResourceProbe?
      withUnsafeMutablePointer(to: &probe) { output in
        desktop_applications_bundle_probe(path, includeIcon ? 1 : 0, output) { context, view in
          if let revision = ApplicationBundlePolicy.copyText(view.revision) {
            context?.assumingMemoryBound(to: ResourceProbe?.self).pointee = ResourceProbe(
              revision: revision,
              rawBundleIdentifier: ApplicationBundlePolicy.copyBundleIdentifier(view))
          }
        }
      }
      return probe
    } ?? nil
  }

  private static func withBundlePath<Value>(
    _ url: URL, _ body: (DesktopApplicationsResourceText) -> Value
  ) -> Value? {
    guard url.isFileURL, NativeCore.isCompatible else { return nil }
    return url.withUnsafeFileSystemRepresentation { path in
      guard let path else { return nil }
      return body(
        DesktopApplicationsResourceText(
          data: UnsafeRawPointer(path).assumingMemoryBound(to: UInt8.self), length: strlen(path)))
    }
  }

  private static func copyBundleIdentifier(_ view: DesktopApplicationsBundleResourceView)
    -> String?
  {
    guard let metadata = view.metadata else { return nil }
    return UnsafeBufferPointer(start: metadata, count: view.metadata_length)
      .first { copyText($0.key) == "CFBundleIdentifier" }
      .flatMap { copyText($0.value) }
  }

  private static func copyText(_ text: DesktopApplicationsResourceText) -> String? {
    guard let data = text.data else { return nil }
    return String(decoding: UnsafeBufferPointer(start: data, count: text.length), as: UTF8.self)
  }
}
