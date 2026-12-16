import AppKit
import CDesktopApplications
import DesktopApplications

enum NativeApplicationRuntime {
  enum SnapshotQuery: UInt32 {
    case current = 0
    case process = 1
    case workspace = 2
    case bundle = 3
    case frontmost = 4
    case workspaceWithActivationPolicy = 5
  }

  enum NameQuery: UInt32 {
    case frontmostBundleIdentifier = 0
    case bundleDisplayName = 2
  }

  enum Control: UInt32 {
    case activate = 0
    case hide = 1
    case terminate = 2
    case forceTerminate = 3
  }

  static var isCompatible: Bool {
    desktop_applications_abi_version() == DESKTOP_APPLICATIONS_ABI_VERSION
  }

  static let releaseObserverContext: @convention(c) (UnsafeMutableRawPointer?) -> Void = {
    if let context = $0 { Unmanaged<AnyObject>.fromOpaque(context).release() }
  }

  @MainActor
  static func activateCurrentApplication(options: NSApplication.ActivationOptions)
    -> ApplicationRequestResult<ApplicationOperationError>
  {
    guard isCompatible else { return .failed(.applicationNotFound) }
    return requestResult(
      desktop_applications_macos_activate_current(Int(bitPattern: options.rawValue)))
  }

  @MainActor
  static func control(
    _ target: ApplicationSnapshot, operation: Control, options: NSApplication.ActivationOptions = []
  ) -> ApplicationRequestResult<ApplicationOperationError> {
    guard isCompatible else { return .failed(.processIdentityUnavailable) }
    return target.withNativeTarget {
      requestResult(
        desktop_applications_macos_control(
          $0, operation.rawValue, Int(bitPattern: options.rawValue)))
    }
  }

  private static func requestResult(_ status: DesktopApplicationsMacosControlStatus)
    -> ApplicationRequestResult<ApplicationOperationError>
  {
    switch status {
    case DesktopApplicationsMacosControlStatus_Accepted: .requestAccepted
    case DesktopApplicationsMacosControlStatus_InvalidProcessIdentifier:
      .failed(.invalidProcessIdentifier)
    case DesktopApplicationsMacosControlStatus_InvalidBundleIdentifier:
      .failed(.invalidBundleIdentifier)
    case DesktopApplicationsMacosControlStatus_ApplicationNotFound: .failed(.applicationNotFound)
    case DesktopApplicationsMacosControlStatus_ApplicationTerminated:
      .failed(.applicationTerminated)
    case DesktopApplicationsMacosControlStatus_ApplicationBundleIdentifierUnavailable:
      .failed(.applicationBundleIdentifierUnavailable)
    case DesktopApplicationsMacosControlStatus_ApplicationBundleIdentifierMismatch:
      .failed(.applicationBundleIdentifierMismatch)
    case DesktopApplicationsMacosControlStatus_RequestRejected: .failed(.requestRejected)
    case DesktopApplicationsMacosControlStatus_ProcessIdentityMismatch:
      .failed(.processIdentityMismatch)
    default: .failed(.processIdentityUnavailable)
    }
  }

  static func installedApplicationURL(in workspace: NSWorkspace, bundleIdentifier: String) -> URL? {
    withObject(workspace) { workspace in
      let object = readObjects(matching: bundleIdentifier) {
        desktop_applications_macos_installed_application_url(workspace, $0, $1, $2)
      }.first
      return (object as? NSURL).map { $0 as URL }
    }
  }

  static func installedApplicationURLs(in workspace: NSWorkspace, bundleIdentifier: String) -> [URL]
  {
    withObject(workspace) { workspace in
      readObjects(matching: bundleIdentifier) {
        desktop_applications_macos_installed_application_urls(workspace, $0, $1, $2)
      }.compactMap { ($0 as? NSURL).map { $0 as URL } }
    }
  }

  static func snapshot(for application: NSRunningApplication) -> ApplicationSnapshot? {
    withObject(application) { application in
      readSnapshots { desktop_applications_macos_application_snapshot(application, $0, $1) }.first
    }
  }

  static func snapshots(
    _ query: SnapshotQuery, in workspace: NSWorkspace, argument: Int = 0,
    bundleIdentifier: String = ""
  ) -> [ApplicationSnapshot] {
    withObject(workspace) { workspace in
      withText(bundleIdentifier) { identifier in
        readSnapshots {
          desktop_applications_macos_visit_snapshots(
            workspace, query.rawValue, argument, identifier, $0, $1)
        }
      }
    }
  }

  static func name(
    _ query: NameQuery, in workspace: NSWorkspace, bundleIdentifier: String = ""
  ) -> String? {
    guard isCompatible else { return nil }
    return withObject(workspace) { workspace in
      withText(bundleIdentifier) { identifier in
        var name: String?
        withUnsafeMutablePointer(to: &name) { output in
          desktop_applications_macos_visit_names(workspace, query.rawValue, identifier, output) {
            context, view in
            context?.assumingMemoryBound(to: String?.self).pointee =
              NativeApplicationRuntime.copyText(view)
          }
        }
        return name
      }
    }
  }

  static var defaultSearchDirectories: [String] {
    guard isCompatible else { return [] }
    var directories: [String] = []
    withUnsafeMutablePointer(to: &directories) { output in
      desktop_applications_macos_visit_default_search_directories(output) { context, view in
        guard let context, let directory = NativeApplicationRuntime.copyText(view) else { return }
        context.assumingMemoryBound(to: [String].self).pointee.append(directory)
      }
    }
    return directories
  }

  private static func readSnapshots(
    _ read: (UnsafeMutableRawPointer, DesktopApplicationsMacosSnapshotVisitor) -> Void
  ) -> [ApplicationSnapshot] {
    guard isCompatible else { return [] }
    var snapshots: [ApplicationSnapshot] = []
    withUnsafeMutablePointer(to: &snapshots) { output in
      read(output) { context, view in
        guard let context, let view else { return }
        context.assumingMemoryBound(to: [ApplicationSnapshot].self).pointee.append(
          NativeApplicationRuntime.copySnapshot(view))
      }
    }
    return snapshots
  }

  static func copySnapshot(_ view: UnsafePointer<DesktopApplicationsMacosSnapshotView>)
    -> ApplicationSnapshot
  {
    let snapshot = view.pointee
    return ApplicationSnapshot(
      processIdentifier: Int32(exactly: snapshot.process_id) ?? 0,
      bundleIdentifier: copyText(snapshot.bundle_identifier),
      displayName: copyText(snapshot.display_name),
      isTerminated: snapshot.terminated != 0,
      startTime: snapshot.start_time)
  }

  static func withObject<Value>(
    _ object: AnyObject, _ body: (UnsafeRawPointer) -> Value
  ) -> Value {
    withExtendedLifetime(object) {
      body(UnsafeRawPointer(Unmanaged.passUnretained(object).toOpaque()))
    }
  }

  static func readObjects(
    _ read: (UnsafeMutableRawPointer, DesktopApplicationsMacosObjectVisitor) -> Void
  ) -> [AnyObject] {
    guard isCompatible else { return [] }
    var objects: [AnyObject] = []
    withUnsafeMutablePointer(to: &objects) { output in
      read(output) { context, object in
        guard let context, let object else { return }
        // The borrowed object becomes a strong Swift reference before the visitor returns.
        context.assumingMemoryBound(to: [AnyObject].self).pointee.append(
          Unmanaged<AnyObject>.fromOpaque(object).takeUnretainedValue())
      }
    }
    return objects
  }

  private static func readObjects(
    matching identifier: String,
    _ read: (
      DesktopApplicationsResourceText, UnsafeMutableRawPointer,
      DesktopApplicationsMacosObjectVisitor
    ) -> Void
  ) -> [AnyObject] {
    withText(identifier) { view in
      readObjects { read(view, $0, $1) }
    }
  }

  static func withText<Value>(
    _ text: String, _ body: (DesktopApplicationsResourceText) -> Value
  ) -> Value {
    var text = text
    return text.withUTF8 { bytes in
      body(DesktopApplicationsResourceText(data: bytes.baseAddress, length: bytes.count))
    }
  }

  static func copyText(_ text: DesktopApplicationsResourceText) -> String? {
    guard let data = text.data else { return nil }
    return String(decoding: UnsafeBufferPointer(start: data, count: text.length), as: UTF8.self)
  }
}

final class NativeObservationContext<Element: Sendable>: Sendable {
  let continuation: AsyncStream<Element>.Continuation

  init(_ continuation: AsyncStream<Element>.Continuation) {
    self.continuation = continuation
  }
}
