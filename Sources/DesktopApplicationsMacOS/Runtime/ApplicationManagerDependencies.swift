import AppKit
import Foundation

struct ApplicationManagerDependencies {
  let requestConfiguredApplicationOpening:
    @MainActor @Sendable (
      _ workspace: NSWorkspace,
      _ url: URL,
      _ configuration: NSWorkspace.OpenConfiguration,
      _ completion: @escaping @Sendable (Bool) -> Void
    ) -> Void

  static func live() -> Self {
    Self(requestConfiguredApplicationOpening: NativeApplicationRuntime.requestOpening)
  }
}
