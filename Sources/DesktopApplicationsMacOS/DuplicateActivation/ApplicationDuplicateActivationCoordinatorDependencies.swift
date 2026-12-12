import AppKit
import Foundation

protocol ApplicationDuplicateActivationNotificationCenter {
  func post(name: Notification.Name, object: String?)
  func addObserver(
    forName name: Notification.Name?,
    object: Any?,
    queue: OperationQueue?,
    using block: @escaping @Sendable (Notification) -> Void
  ) -> NSObjectProtocol
  func removeObserver(_ observer: Any)
}

extension DistributedNotificationCenter: ApplicationDuplicateActivationNotificationCenter {}

struct ApplicationDuplicateActivationCoordinatorDependencies {
  private(set) var activateCurrentApplication:
    @MainActor @Sendable (NSApplication.ActivationOptions) -> Bool = {
      _ in false
    }
  private(set) var currentProcessIdentifier: @MainActor @Sendable () -> pid_t = { 0 }
  private(set) var runningProcessIdentifiers: @MainActor @Sendable (String) -> [pid_t] = { _ in [] }
  let notificationCenter: any ApplicationDuplicateActivationNotificationCenter

  static func live() -> Self {
    Self(
      activateCurrentApplication: { options in
        NSRunningApplication.current.activate(options: options)
      },
      currentProcessIdentifier: { ProcessInfo.processInfo.processIdentifier },
      runningProcessIdentifiers: { bundleIdentifier in
        NSRunningApplication
          .runningApplications(withBundleIdentifier: bundleIdentifier)
          .map(\.processIdentifier)
      },
      notificationCenter: DistributedNotificationCenter.default()
    )
  }
}
