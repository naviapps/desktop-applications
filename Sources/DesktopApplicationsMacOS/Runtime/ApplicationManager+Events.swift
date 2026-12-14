import AppKit
import DesktopApplications
import Foundation

extension ApplicationManager {
  /// Subscribes synchronously to the requested application lifecycle events.
  /// The default observes every lifecycle. Events received after subscription
  /// buffer until consumed; an empty set returns a finished stream.
  public func events(
    lifecycles: Set<ApplicationEvent.Lifecycle> = Set(ApplicationEvent.Lifecycle.allCases)
  ) -> AsyncStream<ApplicationEvent> {
    AsyncStream { continuation in
      guard !lifecycles.isEmpty,
        let center = dependencies.eventNotificationCenter(workspace)
      else {
        continuation.finish()
        return
      }

      let tokens = lifecycles.map { lifecycle in
        center.addObserver(
          forName: Self.eventNotificationName(for: lifecycle),
          object: nil,
          queue: .main
        ) { notification in
          guard let snapshot = Self.applicationSnapshot(from: notification) else {
            return
          }
          continuation.yield(ApplicationEvent(lifecycle: lifecycle, application: snapshot))
        }
      }
      let observers = RuntimeEventObserverTokens(center: center, tokens: tokens)
      continuation.onTermination = { _ in observers.cancel() }
    }
  }

  nonisolated private static func applicationSnapshot(
    from notification: Notification
  ) -> ApplicationSnapshot? {
    guard
      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
        as? NSRunningApplication
    else { return nil }
    return ApplicationSnapshot(runningApplication: app)
  }

  nonisolated private static func eventNotificationName(
    for lifecycle: ApplicationEvent.Lifecycle
  ) -> Notification.Name {
    switch lifecycle {
    case .launched:
      NSWorkspace.didLaunchApplicationNotification
    case .terminated:
      NSWorkspace.didTerminateApplicationNotification
    case .activated:
      NSWorkspace.didActivateApplicationNotification
    case .deactivated:
      NSWorkspace.didDeactivateApplicationNotification
    }
  }
}

private final class RuntimeEventObserverTokens: @unchecked Sendable {
  private let center: NotificationCenter
  private let lock = NSLock()
  private var tokens: [NSObjectProtocol]

  init(center: NotificationCenter, tokens: [NSObjectProtocol]) {
    self.center = center
    self.tokens = tokens
  }

  func cancel() {
    lock.lock()
    let tokens = self.tokens
    self.tokens = []
    lock.unlock()

    for token in tokens {
      center.removeObserver(token)
    }
  }

  deinit {
    cancel()
  }
}
