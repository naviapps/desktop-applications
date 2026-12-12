import AppKit
import Foundation
import XCTest

@testable import DesktopApplicationsMacOS

let duplicateActivationBundleIdentifier = "com.example.app"
let duplicateActivationCurrentProcessIdentifier: pid_t = 100
let duplicateActivationProcessIdentifier: pid_t = 200
let duplicateActivationNotificationName = Notification.Name(
  "test.duplicate-process-activation-request"
)

final class FakeDuplicateActivationNotificationCenter:
  ApplicationDuplicateActivationNotificationCenter
{
  private final class ObserverToken: NSObject {}

  struct Post: Equatable {
    let name: Notification.Name
    let object: String?
  }

  struct ObserverRegistration {
    let name: Notification.Name?
    let object: String?
    let queue: OperationQueue?
    let block: @Sendable (Notification) -> Void
  }

  private(set) var posts: [Post] = []
  private(set) var observerRegistrations: [ObjectIdentifier: ObserverRegistration] = [:]
  private(set) var removedObservers: [ObjectIdentifier] = []
  func post(name: Notification.Name, object: String?) {
    posts.append(Post(name: name, object: object))
  }

  func addObserver(
    forName name: Notification.Name?,
    object: Any?,
    queue: OperationQueue?,
    using block: @escaping @Sendable (Notification) -> Void
  ) -> NSObjectProtocol {
    let observer = ObserverToken()
    observerRegistrations[ObjectIdentifier(observer)] = ObserverRegistration(
      name: name, object: object as? String, queue: queue, block: block)
    return observer
  }

  func removeObserver(_ observer: Any) {
    let identifier = ObjectIdentifier(observer as AnyObject)
    removedObservers.append(identifier)
    observerRegistrations[identifier] = nil
  }

  @discardableResult
  func trigger(name: Notification.Name, bundleIdentifier: String) -> Int {
    let matching = observerRegistrations.values.filter {
      $0.name == name && $0.object == bundleIdentifier
    }
    for observer in matching {
      observer.block(Notification(name: name, object: bundleIdentifier))
    }
    return matching.count
  }
}

@MainActor
final class FakeRunningProcessIdentifiers {
  var identifiers: [pid_t]

  init(_ identifiers: [pid_t]) {
    self.identifiers = identifiers
  }
}

func duplicateActivationPost(
  name: Notification.Name = duplicateActivationNotificationName,
  bundleIdentifier: String = duplicateActivationBundleIdentifier
) -> FakeDuplicateActivationNotificationCenter.Post {
  .init(name: name, object: bundleIdentifier)
}

@MainActor
func makeDuplicateActivationCoordinator(
  bundleIdentifier: String = duplicateActivationBundleIdentifier,
  notificationName: Notification.Name? = duplicateActivationNotificationName,
  currentProcessIdentifier: pid_t = duplicateActivationCurrentProcessIdentifier,
  runningProcessIdentifiers: [pid_t],
  notificationCenter: FakeDuplicateActivationNotificationCenter,
  activateCurrentApplication:
    @escaping @MainActor @Sendable (_ options: NSApplication.ActivationOptions) -> Bool = {
      _ in true
    },
  file: StaticString = #filePath,
  line: UInt = #line
) throws -> ApplicationDuplicateActivationCoordinator {
  try makeDuplicateActivationCoordinator(
    bundleIdentifier: bundleIdentifier,
    notificationName: notificationName,
    currentProcessIdentifier: { currentProcessIdentifier },
    runningProcessIdentifiers: { lookedUpBundleIdentifier in
      XCTAssertEqual(
        lookedUpBundleIdentifier,
        duplicateActivationBundleIdentifier,
        file: file,
        line: line
      )
      return runningProcessIdentifiers
    },
    notificationCenter: notificationCenter,
    activateCurrentApplication: activateCurrentApplication
  )
}

@MainActor
func makeDuplicateActivationCoordinator(
  bundleIdentifier: String = duplicateActivationBundleIdentifier,
  notificationName: Notification.Name? = duplicateActivationNotificationName,
  currentProcessIdentifier:
    @escaping @MainActor @Sendable () -> pid_t =
    {
      duplicateActivationCurrentProcessIdentifier
    },
  runningProcessIdentifiers:
    @escaping @MainActor @Sendable (_ bundleIdentifier: String) -> [pid_t],
  notificationCenter: FakeDuplicateActivationNotificationCenter,
  activateCurrentApplication:
    @escaping @MainActor @Sendable (_ options: NSApplication.ActivationOptions) -> Bool = {
      _ in true
    }
) throws -> ApplicationDuplicateActivationCoordinator {
  try ApplicationDuplicateActivationCoordinator(
    bundleIdentifier: bundleIdentifier,
    notificationName: notificationName,
    dependencies: ApplicationDuplicateActivationCoordinatorDependencies(
      activateCurrentApplication: activateCurrentApplication,
      currentProcessIdentifier: currentProcessIdentifier,
      runningProcessIdentifiers: runningProcessIdentifiers,
      notificationCenter: notificationCenter
    )
  )
}
