import CDesktopApplications
import DesktopApplications

extension ApplicationManager {
  /// Subscribes synchronously to the requested application lifecycle events.
  /// The default observes every lifecycle. Events received after subscription
  /// buffer until consumed; an empty set returns a finished stream.
  public func events(
    lifecycles: Set<ApplicationEvent.Lifecycle> = Set(ApplicationEvent.Lifecycle.allCases)
  ) -> AsyncStream<ApplicationEvent> {
    AsyncStream { continuation in
      guard !lifecycles.isEmpty, NativeApplicationRuntime.isCompatible else {
        continuation.finish()
        return
      }
      let mask = lifecycles.reduce(UInt32(0)) { $0 | $1.nativeBit }
      let context = Unmanaged.passRetained(NativeObservationContext(continuation)).toOpaque()
      let token = NativeApplicationRuntime.withObject(workspace) {
        desktop_applications_macos_observe_events(
          $0, mask, yieldApplicationEvent, context, NativeApplicationRuntime.releaseObserverContext)
      }
      guard let token else {
        continuation.finish()
        return
      }
      let subscription = NativeEventSubscription(token: token)
      continuation.onTermination = { _ in
        desktop_applications_macos_cancel_events(subscription.token)
      }
    }
  }
}

private func yieldApplicationEvent(
  _ context: UnsafeMutableRawPointer?, _ event: UInt32,
  _ snapshot: UnsafePointer<DesktopApplicationsMacosSnapshotView>?
) {
  guard let context, let lifecycle = ApplicationEvent.Lifecycle(nativeBit: event), let snapshot
  else { return }
  let subscription = Unmanaged<NativeObservationContext<ApplicationEvent>>.fromOpaque(context)
    .takeUnretainedValue()
  subscription.continuation.yield(
    ApplicationEvent(
      lifecycle: lifecycle, application: NativeApplicationRuntime.copySnapshot(snapshot)))
}

extension ApplicationEvent.Lifecycle {
  fileprivate init?(nativeBit: UInt32) {
    guard let lifecycle = Self.allCases.first(where: { $0.nativeBit == nativeBit }) else {
      return nil
    }
    self = lifecycle
  }

  fileprivate var nativeBit: UInt32 {
    switch self {
    case .launched: UInt32(DESKTOP_APPLICATIONS_MACOS_EVENT_LAUNCHED)
    case .terminated: UInt32(DESKTOP_APPLICATIONS_MACOS_EVENT_TERMINATED)
    case .activated: UInt32(DESKTOP_APPLICATIONS_MACOS_EVENT_ACTIVATED)
    case .deactivated: UInt32(DESKTOP_APPLICATIONS_MACOS_EVENT_DEACTIVATED)
    }
  }
}

// The native token is consumed once by AsyncStream and permits cancellation from any thread.
private struct NativeEventSubscription: @unchecked Sendable {
  let token: OpaquePointer
}
