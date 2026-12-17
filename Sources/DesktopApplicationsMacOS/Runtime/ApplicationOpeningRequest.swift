import CDesktopApplications

// Rust serializes the gate. The Swift owner keeps its handle live through every call.
final class ApplicationOpeningRequest: @unchecked Sendable {
  private let handle: OpaquePointer

  init?() {
    guard NativeApplicationRuntime.isCompatible,
      let handle = desktop_applications_macos_opening_request_create()
    else { return nil }
    self.handle = handle
  }

  deinit { desktop_applications_macos_opening_request_destroy(handle) }

  /// Installs the continuation and asks Rust whether to dispatch.
  func begin(_ continuation: CheckedContinuation<Bool?, Never>) -> Bool {
    let context = Unmanaged.passRetained(OpeningCompletion(continuation: continuation)).toOpaque()
    return withExtendedLifetime(self) {
      desktop_applications_macos_opening_request_begin(
        handle, resumeOpeningRequest, context, NativeApplicationRuntime.releaseObserverContext) != 0
    }
  }

  func cancel() {
    finish(DesktopApplicationsMacosOpeningRequestOutcome_Cancelled)
  }

  func complete(_ accepted: Bool) {
    finish(
      accepted
        ? DesktopApplicationsMacosOpeningRequestOutcome_Accepted
        : DesktopApplicationsMacosOpeningRequestOutcome_Rejected)
  }

  private func finish(_ outcome: DesktopApplicationsMacosOpeningRequestOutcome) {
    withExtendedLifetime(self) {
      desktop_applications_macos_opening_request_finish(handle, outcome)
    }
  }
}

private final class OpeningCompletion: Sendable {
  let continuation: CheckedContinuation<Bool?, Never>

  init(continuation: CheckedContinuation<Bool?, Never>) {
    self.continuation = continuation
  }
}

private func resumeOpeningRequest(
  _ context: UnsafeMutableRawPointer?, _ outcome: DesktopApplicationsMacosOpeningRequestOutcome
) {
  guard let context else { return }
  let completion = Unmanaged<OpeningCompletion>.fromOpaque(context).takeUnretainedValue()
  switch outcome {
  case DesktopApplicationsMacosOpeningRequestOutcome_Accepted:
    completion.continuation.resume(returning: true)
  case DesktopApplicationsMacosOpeningRequestOutcome_Rejected:
    completion.continuation.resume(returning: false)
  default:
    completion.continuation.resume(returning: nil)
  }
}
