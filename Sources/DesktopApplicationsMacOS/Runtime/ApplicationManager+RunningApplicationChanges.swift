import AppKit
import Foundation

extension ApplicationManager {
  /// Subscribes before returning to changes in workspace membership or activation policy.
  ///
  /// Each value invalidates the current snapshot. Notifications may coalesce; requery
  /// `runningApplications(activationPolicy:)` using the caller's filter. Cancel the
  /// consuming task to end observation.
  public func runningApplicationChanges() -> AsyncStream<Void> {
    Self.runningApplicationChanges(
      in: workspace, membership: \.runningApplications, policy: \.activationPolicy)
  }

  static func runningApplicationChanges<Workspace: NSObject, Application: NSObject>(
    in workspace: Workspace,
    membership: KeyPath<Workspace, [Application]>,
    policy: KeyPath<Application, NSApplication.ActivationPolicy>
  ) -> AsyncStream<Void> {
    let (invalidations, invalidate) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let (changes, continuation) = AsyncStream<Void>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    var observations: [Application: NSKeyValueObservation] = [:]

    @MainActor func reconcile() {
      // AppKit can return another reference to the same process. PIDs may be reused.
      let current = Set(workspace[keyPath: membership])
      for application in observations.keys where !current.contains(application) {
        observations.removeValue(forKey: application)?.invalidate()
      }
      for application in current where observations[application] == nil {
        observations[application] = application.observe(policy) { @Sendable _, _ in
          invalidate.yield(())
        }
      }
    }

    let membershipObservation = workspace.observe(membership) { @Sendable _, _ in
      invalidate.yield(())
    }
    reconcile()

    let task = Task { @MainActor in
      defer {
        membershipObservation.invalidate()
        for observation in observations.values { observation.invalidate() }
        invalidate.finish()
        continuation.finish()
      }
      for await _ in invalidations {
        guard !Task.isCancelled else { return }
        reconcile()
        continuation.yield(())
      }
    }
    continuation.onTermination = { _ in task.cancel() }
    return changes
  }
}
