import AppKit
import CDesktopApplications
import DesktopApplications

@MainActor
extension NativeApplicationRuntime {
  enum OpeningTarget {
    case bundle(URL, expectedIdentifier: String?, NSWorkspace.OpenConfiguration)
    case registered(String, NSWorkspace.OpenConfiguration)
    case launch(String, searchDirectories: [String])
  }

  enum OpeningSource {
    case bundle, registered, path, name

    init(_ source: DesktopApplicationsMacosOpeningSource) {
      switch source {
      case DesktopApplicationsMacosOpeningSource_Registered: self = .registered
      case DesktopApplicationsMacosOpeningSource_ExplicitPath: self = .path
      case DesktopApplicationsMacosOpeningSource_Named: self = .name
      default: self = .bundle
      }
    }

    func targetFailure(_ error: ApplicationLaunchError) -> ApplicationTargetLaunchError {
      switch self {
      case .registered: .registeredOpenFailed(error)
      case .path: .pathOpenFailed(error)
      case .name: .namedOpenFailed(error)
      case .bundle: .unresolved
      }
    }
  }

  struct Opening {
    let url: URL
    let configuration: NSWorkspace.OpenConfiguration
    let source: OpeningSource
  }

  enum OpeningFailure: Error {
    case cancelled, invalidInput, unresolved, invalidPath, pathNotFound
    case bundle(ApplicationLaunchError, OpeningSource)
  }

  static func resolveOpening(_ target: OpeningTarget, in workspace: NSWorkspace)
    -> Result<Opening, OpeningFailure>
  {
    guard isCompatible else { return .failure(.invalidInput) }
    return withObject(workspace) { workspace in
      switch target {
      case .bundle(let url, let expectedIdentifier, let configuration):
        return withObject(url as NSURL) { url in
          withObject(configuration) { configuration in
            withOpeningText(expectedIdentifier) { value in
              resolveOpening(
                .init(
                  kind: 0, url: url, configuration: configuration, value: value,
                  search_directories: nil, search_directory_count: 0),
                in: workspace)
            }
          }
        }
      case .registered(let identifier, let configuration):
        return withObject(configuration) { configuration in
          withOpeningText(identifier) { value in
            resolveOpening(
              .init(
                kind: 1, url: nil, configuration: configuration, value: value,
                search_directories: nil, search_directory_count: 0),
              in: workspace)
          }
        }
      case .launch(let target, let searchDirectories):
        return withSearchDirectories(searchDirectories) { directories in
          withOpeningText(target) { value in
            resolveOpening(
              .init(
                kind: 2, url: nil, configuration: nil, value: value,
                search_directories: directories.baseAddress,
                search_directory_count: directories.count),
              in: workspace)
          }
        }
      }
    }
  }

  static func installedApplicationURL(named name: String, searchDirectories: [String]) -> URL? {
    let object = withText(name) { name in
      withSearchDirectories(searchDirectories) { directories in
        readObjects { output, visit in
          desktop_applications_macos_installed_application_url_by_name(
            name, directories.baseAddress, directories.count, output, visit)
        }.first
      }
    }
    return (object as? NSURL).map { $0 as URL }
  }

  private static func withSearchDirectories<Value>(
    _ searchDirectories: [String],
    _ body: (UnsafeBufferPointer<DesktopApplicationsResourceText>) -> Value
  ) -> Value {
    let directories = searchDirectories.map { Data($0.utf8) as NSData }
    let views = directories.map {
      DesktopApplicationsResourceText(
        data: $0.bytes.assumingMemoryBound(to: UInt8.self), length: $0.length)
    }
    return withExtendedLifetime(directories) { views.withUnsafeBufferPointer(body) }
  }

  private static func withOpeningText<Value>(
    _ text: String?, _ body: (UnsafePointer<DesktopApplicationsResourceText>?) -> Value
  ) -> Value {
    guard let text else { return body(nil) }
    return withText(text) { text in
      withUnsafePointer(to: text) { body($0) }
    }
  }

  private typealias OpeningObjects = (url: URL, configuration: NSWorkspace.OpenConfiguration)

  private static func resolveOpening(
    _ input: DesktopApplicationsMacosOpeningTargetView, in workspace: UnsafeRawPointer
  ) -> Result<Opening, OpeningFailure> {
    var objects: OpeningObjects?
    let result = withUnsafeMutablePointer(to: &objects) { output in
      desktop_applications_macos_resolve_opening(
        workspace, input, output, { _ in Task.isCancelled ? 1 : 0 }
      ) { context, url, configuration in
        guard let context, let url, let configuration else { return }
        let resolvedURL = Unmanaged<NSURL>.fromOpaque(url).takeUnretainedValue() as URL
        let resolvedConfiguration = Unmanaged<NSWorkspace.OpenConfiguration>.fromOpaque(
          configuration
        )
        .takeUnretainedValue()
        context.assumingMemoryBound(to: OpeningObjects?.self).pointee =
          (resolvedURL, resolvedConfiguration)
      }
    }
    let source = OpeningSource(result.source)
    switch result.status {
    case DesktopApplicationsMacosOpeningStatus_Resolved:
      guard let objects else { return .failure(.invalidInput) }
      return .success(
        Opening(url: objects.url, configuration: objects.configuration, source: source))
    case DesktopApplicationsMacosOpeningStatus_Cancelled: return .failure(.cancelled)
    case DesktopApplicationsMacosOpeningStatus_Unresolved: return .failure(.unresolved)
    case DesktopApplicationsMacosOpeningStatus_InvalidPath: return .failure(.invalidPath)
    case DesktopApplicationsMacosOpeningStatus_PathNotFound: return .failure(.pathNotFound)
    case DesktopApplicationsMacosOpeningStatus_InvalidApplicationBundleUrl:
      return .failure(.bundle(.invalidApplicationBundleURL, source))
    case DesktopApplicationsMacosOpeningStatus_InvalidBundleIdentifier:
      return .failure(.bundle(.invalidBundleIdentifier, source))
    case DesktopApplicationsMacosOpeningStatus_InstalledApplicationNotFound:
      return .failure(.bundle(.installedApplicationNotFound, source))
    case DesktopApplicationsMacosOpeningStatus_ApplicationBundleNotFound:
      return .failure(.bundle(.applicationBundleNotFound, source))
    case DesktopApplicationsMacosOpeningStatus_RequestRejected:
      return .failure(.bundle(.requestRejected, source))
    default: return .failure(.invalidInput)
    }
  }

  static func requestOpening(
    in workspace: NSWorkspace, at url: URL, configuration: NSWorkspace.OpenConfiguration,
    completion: @escaping @Sendable (Bool) -> Void
  ) {
    guard isCompatible else {
      completion(false)
      return
    }
    let context = Unmanaged.passRetained(NativeOpeningCompletion(complete: completion)).toOpaque()
    let started = withObject(workspace) { workspace in
      withObject(url as NSURL) { url in
        withObject(configuration) { configuration in
          desktop_applications_macos_request_opening(
            workspace, url, configuration, completeNativeOpening, context, releaseObserverContext)
        }
      }
    }
    if started == 0 { completion(false) }
  }
}

private func completeNativeOpening(_ context: UnsafeMutableRawPointer?, _ accepted: UInt8) {
  guard let context else { return }
  Unmanaged<NativeOpeningCompletion>.fromOpaque(context).takeUnretainedValue()
    .complete(accepted == 1)
}

private final class NativeOpeningCompletion: Sendable {
  let complete: @Sendable (Bool) -> Void

  init(complete: @escaping @Sendable (Bool) -> Void) {
    self.complete = complete
  }
}
