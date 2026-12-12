import Darwin
import DesktopApplications

func applicationRuntimeSnapshot(
  processIdentifier: pid_t = 456,
  bundleIdentifier: String? = "com.example.app",
  displayName: String? = "Example",
  isTerminated: Bool = false,
  startTime: UInt64 = 1
) -> ApplicationSnapshot {
  ApplicationSnapshot(
    processIdentifier: processIdentifier,
    bundleIdentifier: bundleIdentifier,
    displayName: displayName,
    isTerminated: isTerminated,
    startTime: startTime
  )
}
