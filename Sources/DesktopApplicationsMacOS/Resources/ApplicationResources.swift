import AppKit
import CDesktopApplications

/// Native display names and icons. Hosts own selection, ordering and fallback UI.
@MainActor
public final class ApplicationResources {
  public static let shared = ApplicationResources()

  private let handle: OpaquePointer?

  public init(workspace: NSWorkspace = .shared) {
    guard NativeApplicationRuntime.isCompatible else {
      handle = nil
      return
    }
    handle = NativeApplicationRuntime.withObject(workspace) {
      desktop_applications_macos_resources_create($0)
    }
  }

  isolated deinit { desktop_applications_macos_resources_destroy(handle) }

  /// Reads the first nonblank name from matching running applications,
  /// then the current registered installation.
  public func displayName(forBundleIdentifier bundleIdentifier: String) -> String? {
    guard let handle else { return nil }
    var name: String?
    withExtendedLifetime(self) {
      NativeApplicationRuntime.withText(bundleIdentifier) { identifier in
        withUnsafeMutablePointer(to: &name) { output in
          desktop_applications_macos_resources_display_name(handle, identifier, output) {
            context, value in
            context?.assumingMemoryBound(to: String?.self).pointee =
              NativeApplicationRuntime.copyText(value)
          }
        }
      }
    }
    return name
  }

  /// Returns an installation's native icon, or nil. Missing lookups are never cached.
  public func icon(forBundleIdentifier bundleIdentifier: String) -> NSImage? {
    guard let handle else { return nil }
    var icon: NSImage?
    withExtendedLifetime(self) {
      NativeApplicationRuntime.withText(bundleIdentifier) { identifier in
        withUnsafeMutablePointer(to: &icon) { output in
          desktop_applications_macos_resources_icon(handle, identifier, output) { context, image in
            guard let context, let image else { return }
            context.assumingMemoryBound(to: NSImage?.self).pointee =
              Unmanaged<NSImage>.fromOpaque(image).takeUnretainedValue()
          }
        }
      }
    }
    return icon
  }

  /// Clears every copy and variant of an identifier, or the entire cache.
  /// An invalid identifier leaves cached resources intact.
  /// Call after external resource edits that do not alter observed file metadata.
  public func invalidate(bundleIdentifier: String? = nil) {
    guard let handle else { return }
    withExtendedLifetime(self) {
      if let bundleIdentifier {
        NativeApplicationRuntime.withText(bundleIdentifier) { identifier in
          withUnsafePointer(to: identifier) {
            desktop_applications_macos_resources_invalidate(handle, $0)
          }
        }
      } else {
        desktop_applications_macos_resources_invalidate(handle, nil)
      }
    }
  }
}
