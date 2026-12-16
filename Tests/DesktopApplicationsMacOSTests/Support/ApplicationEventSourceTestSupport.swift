import AppKit
import DesktopApplications
import Synchronization

@testable import DesktopApplicationsMacOS

final class TestApplicationEventNotificationCenter: NotificationCenter, @unchecked Sendable {
  private let observerTokens = Mutex(Set<ObjectIdentifier>())
  private let observerRemoved: @Sendable () -> Void

  init(observerRemoved: @escaping @Sendable () -> Void = {}) {
    self.observerRemoved = observerRemoved
    super.init()
  }

  var observerCount: Int {
    observerTokens.withLock { $0.count }
  }

  override func addObserver(
    forName name: Notification.Name?,
    object: Any?,
    queue: OperationQueue?,
    using block: @escaping @Sendable (Notification) -> Void
  ) -> NSObjectProtocol {
    let token = super.addObserver(forName: name, object: object, queue: queue, using: block)
    _ = observerTokens.withLock { $0.insert(ObjectIdentifier(token as AnyObject)) }
    return token
  }

  override func removeObserver(_ observer: Any) {
    super.removeObserver(observer)
    let removed = observerTokens.withLock { $0.remove(ObjectIdentifier(observer as AnyObject)) }
    if removed != nil { observerRemoved() }
  }
}

@MainActor
func applicationRuntime(notificationCenter: NotificationCenter) -> ApplicationManager {
  ApplicationManager(workspace: EventWorkspace(notificationCenter: notificationCenter))
}

private final class EventWorkspace: NSWorkspace, @unchecked Sendable {
  private let center: NotificationCenter

  init(notificationCenter: NotificationCenter) {
    center = notificationCenter
    super.init()
  }

  override var notificationCenter: NotificationCenter { center }
}

extension ApplicationEvent.Lifecycle {
  var notificationName: Notification.Name {
    switch self {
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
