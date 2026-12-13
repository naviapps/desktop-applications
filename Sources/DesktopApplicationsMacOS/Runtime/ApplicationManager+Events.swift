import DesktopApplications
import Foundation

extension ApplicationManager {
  /// Subscribes synchronously to the requested application lifecycle events.
  ///
  /// The default observes every lifecycle. Events received after subscription
  /// buffer until consumed; an empty set returns a finished stream.
  public func events(
    lifecycles: Set<ApplicationEvent.Lifecycle> = Set(ApplicationEvent.Lifecycle.allCases)
  ) -> AsyncStream<ApplicationEvent> {
    dependencies.eventSource(workspace).eventStream(lifecycles: lifecycles)
  }

  /// Waits for an application lifecycle event matching the lifecycle and bundle identifier.
  public func waitForApplicationEvent(
    _ lifecycle: ApplicationEvent.Lifecycle,
    bundleIdentifier: String,
    timeout: Duration? = nil
  ) async -> ApplicationEvent? {
    guard !Task.isCancelled, timeout.map({ $0 > .zero }) ?? true else { return nil }
    let deadline = timeout.map { ApplicationEventDeadline(timeout: $0) }
    guard let bundleIdentifier = ApplicationBundleIdentifierInput.trimmedNonEmpty(bundleIdentifier),
      !Task.isCancelled, deadline?.hasElapsed != true
    else {
      return nil
    }
    return await waitForMatchingApplicationEvent(
      lifecycle: lifecycle,
      bundleIdentifier: bundleIdentifier,
      deadline: deadline
    )
  }

  private func waitForMatchingApplicationEvent(
    lifecycle: ApplicationEvent.Lifecycle,
    bundleIdentifier: String,
    deadline: ApplicationEventDeadline?
  ) async -> ApplicationEvent? {
    let stream = events(lifecycles: [lifecycle])
    let identifier = bundleIdentifier.precomposedStringWithCanonicalMapping
    return await withTaskGroup(of: ApplicationEvent?.self) { group in
      group.addTask {
        for await event in stream {
          guard !Task.isCancelled, deadline?.hasElapsed != true else {
            return nil
          }
          // AppKit waits use canonical bundle matching while preserving the recorded snapshot.
          if event.lifecycle == lifecycle, let recorded = event.application.bundleIdentifier,
            recorded.precomposedStringWithCanonicalMapping.utf8.elementsEqual(identifier.utf8)
          {
            return Task.isCancelled || deadline?.hasElapsed == true ? nil : event
          }
        }
        return nil
      }
      if let deadline {
        group.addTask {
          await deadline.sleepUntilElapsed()
          return nil
        }
      }
      let result = await group.next() ?? nil
      group.cancelAll()
      return Task.isCancelled ? nil : result
    }
  }
}

private struct ApplicationEventDeadline {
  let started = ContinuousClock.now
  let timeout: Duration

  var hasElapsed: Bool { started.duration(to: ContinuousClock.now) >= timeout }

  func sleepUntilElapsed() async {
    let clock = ContinuousClock()
    while true {
      let now = clock.now
      let remaining = timeout - started.duration(to: now)
      guard remaining > .zero else { return }
      // An unbounded deadline can overflow the Swift runtime's native timer.
      let delay = min(remaining, .seconds(86_400))
      do { try await clock.sleep(until: now.advanced(by: delay)) } catch { return }
    }
  }
}
