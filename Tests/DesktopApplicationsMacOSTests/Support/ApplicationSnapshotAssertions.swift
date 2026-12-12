import Darwin
import DesktopApplications
import XCTest

func assertApplicationSnapshot(
  _ snapshot: ApplicationSnapshot,
  processIdentifier: pid_t,
  bundleIdentifier: String?,
  displayName: String?,
  isTerminated: Bool = false,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  XCTAssertEqual(snapshot.processIdentifier, processIdentifier, file: file, line: line)
  XCTAssertEqual(snapshot.bundleIdentifier, bundleIdentifier, file: file, line: line)
  XCTAssertEqual(snapshot.displayName, displayName, file: file, line: line)
  XCTAssertEqual(snapshot.isTerminated, isTerminated, file: file, line: line)
}
