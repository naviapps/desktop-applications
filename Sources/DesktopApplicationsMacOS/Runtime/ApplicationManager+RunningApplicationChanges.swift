import CDesktopApplications

extension ApplicationManager {
  /// Subscribes before returning to changes in workspace membership or activation policy.
  ///
  /// Each value invalidates the current snapshot. Notifications may coalesce; requery
  /// `runningApplications(activationPolicy:)` using the caller's filter. Cancel the
  /// consuming task to end observation.
  public func runningApplicationChanges() -> AsyncStream<Void> {
    let (changes, continuation) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    guard NativeApplicationRuntime.isCompatible else {
      continuation.finish()
      return changes
    }

    let (invalidations, invalidate) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let context = Unmanaged.passRetained(NativeObservationContext(invalidate)).toOpaque()
    let token = NativeApplicationRuntime.withObject(workspace) {
      desktop_applications_macos_observe_running_changes(
        $0, yieldRunningApplicationChange, context, NativeApplicationRuntime.releaseObserverContext)
    }
    guard let token else {
      invalidate.finish()
      continuation.finish()
      return changes
    }

    let task = Task { @MainActor in
      defer {
        desktop_applications_macos_cancel_running_changes(token)
        invalidate.finish()
        continuation.finish()
      }
      for await _ in invalidations {
        guard !Task.isCancelled else { return }
        desktop_applications_macos_reconcile_running_changes(token)
        continuation.yield(())
      }
    }
    continuation.onTermination = { _ in task.cancel() }
    return changes
  }
}

// AppKit can deliver KVO from the thread that changed the observed value.
private func yieldRunningApplicationChange(_ context: UnsafeMutableRawPointer?) {
  guard let context else { return }
  let subscription = Unmanaged<NativeObservationContext<Void>>.fromOpaque(context)
    .takeUnretainedValue()
  subscription.continuation.yield(())
}
