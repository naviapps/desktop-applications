import AppKit
import DesktopApplications
import Synchronization

@testable import DesktopApplicationsMacOS

/// Models live notifications by default; tests may explicitly opt in to buffered history.
@MainActor
final class TestApplicationEventSource: ApplicationEventSource {
  private struct EventSubscription {
    let id: Int
    let lifecycles: Set<ApplicationEvent.Lifecycle>
    let continuation: AsyncStream<ApplicationEvent>.Continuation
  }

  private var eventSubscriptions: [EventSubscription] = []
  private var nextEventSubscriptionID = 0
  private var replayedEvents: [ApplicationEvent] = []
  private let replaysPastEvents: Bool

  init(replaysPastEvents: Bool = false) {
    self.replaysPastEvents = replaysPastEvents
  }

  func eventStream(lifecycles: Set<ApplicationEvent.Lifecycle>) -> AsyncStream<ApplicationEvent> {
    AsyncStream { continuation in
      guard !lifecycles.isEmpty else {
        continuation.finish()
        return
      }
      for event in replayedEvents where lifecycles.contains(event.lifecycle) {
        continuation.yield(event)
      }
      nextEventSubscriptionID += 1
      let id = nextEventSubscriptionID
      eventSubscriptions.append(
        EventSubscription(id: id, lifecycles: lifecycles, continuation: continuation)
      )
      continuation.onTermination = { [weak self] _ in
        Task { @MainActor in
          self?.removeEventSubscription(id: id)
        }
      }
    }
  }

  func emit(_ lifecycle: ApplicationEvent.Lifecycle, snapshot: ApplicationSnapshot) {
    let event = ApplicationEvent(lifecycle: lifecycle, application: snapshot)
    if replaysPastEvents { replayedEvents.append(event) }
    for subscription in eventSubscriptions where subscription.lifecycles.contains(event.lifecycle) {
      subscription.continuation.yield(event)
    }
  }

  private func removeEventSubscription(id: Int) {
    eventSubscriptions.removeAll { $0.id == id }
  }
}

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
func applicationRuntime(eventSource: TestApplicationEventSource) -> ApplicationManager {
  ApplicationManager(
    dependencies: ApplicationManagerDependencies(
      eventSource: { _ in eventSource }
    )
  )
}

@MainActor
func applicationRuntime(notificationCenter: NotificationCenter) -> ApplicationManager {
  ApplicationManager(
    dependencies: ApplicationManagerDependencies(
      eventSource: { _ in WorkspaceApplicationEventSource(notificationCenter: notificationCenter) }
    )
  )
}

func applicationRuntimeEventSnapshot(
  processIdentifier: pid_t = 123,
  bundleIdentifier: String = "com.example.event",
  displayName: String = "Example Event App",
  isTerminated: Bool = false
) -> ApplicationSnapshot {
  applicationRuntimeSnapshot(
    processIdentifier: processIdentifier,
    bundleIdentifier: bundleIdentifier,
    displayName: displayName,
    isTerminated: isTerminated,
    startTime: 0
  )
}

@MainActor
func applicationRuntimeEventWaitTask(
  runtime: ApplicationManager,
  lifecycle: ApplicationEvent.Lifecycle,
  bundleIdentifier: String,
  timeout: Duration
) -> Task<ApplicationEvent?, Never> {
  Task {
    await runtime.waitForApplicationEvent(
      lifecycle,
      bundleIdentifier: bundleIdentifier,
      timeout: timeout
    )
  }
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

  var otherLifecycle: Self {
    self == .launched ? .activated : .launched
  }
}
