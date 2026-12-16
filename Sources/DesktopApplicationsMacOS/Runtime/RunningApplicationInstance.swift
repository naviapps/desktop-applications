import AppKit
import CDesktopApplications

/// A recorded instance of a running macOS application with a known launch date.
public struct RunningApplicationInstance: Sendable {
  public let processIdentifier: pid_t
  public let bundleIdentifier: String?
  private let owner: Owner

  /// Records a live application and its exact launch date. This may run off the main actor.
  public nonisolated static func capture(processIdentifier: pid_t) -> Self? {
    guard NativeApplicationRuntime.isCompatible else { return nil }
    return Self(taking: desktop_applications_macos_instance_capture(processIdentifier))
  }

  /// Records the application that is currently frontmost.
  @MainActor
  public static func captureFrontmost() -> Self? {
    captureFrontmost(in: .shared)
  }

  /// Checks whether the process still represents this recorded instance. This may run off the main actor.
  public nonisolated func isCurrent() -> Bool {
    withExtendedLifetime(owner) {
      desktop_applications_macos_instance_is_current(owner.handle) != 0
    }
  }

  /// Checks whether the same application instance is still frontmost.
  @MainActor
  public func isCurrentFrontmost() -> Bool {
    isCurrentFrontmost(in: .shared)
  }

  @MainActor
  static func captureFrontmost(in workspace: NSWorkspace) -> Self? {
    guard NativeApplicationRuntime.isCompatible else { return nil }
    return NativeApplicationRuntime.withObject(workspace) {
      Self(taking: desktop_applications_macos_instance_capture_frontmost($0))
    }
  }

  @MainActor
  func isCurrentFrontmost(in workspace: NSWorkspace) -> Bool {
    withExtendedLifetime(owner) {
      NativeApplicationRuntime.withObject(workspace) {
        desktop_applications_macos_instance_is_current_frontmost(owner.handle, $0) != 0
      }
    }
  }

  private init?(taking handle: OpaquePointer?) {
    guard let handle else { return nil }
    let owner = Owner(handle)
    var bundleIdentifier: String?
    let processIdentifier = withExtendedLifetime(owner) {
      withUnsafeMutablePointer(to: &bundleIdentifier) { output in
        desktop_applications_macos_instance_describe(handle, output) { context, view in
          context?.assumingMemoryBound(to: String?.self).pointee =
            NativeApplicationRuntime.copyText(view)
        }
      }
    }
    guard processIdentifier > 0 else { return nil }
    self.processIdentifier = processIdentifier
    self.bundleIdentifier = bundleIdentifier
    self.owner = owner
  }

  // Rust owns the immutable token and permits shared reads and final release on any thread.
  private final class Owner: @unchecked Sendable {
    let handle: OpaquePointer

    init(_ handle: OpaquePointer) { self.handle = handle }

    deinit { desktop_applications_macos_instance_destroy(handle) }
  }
}
