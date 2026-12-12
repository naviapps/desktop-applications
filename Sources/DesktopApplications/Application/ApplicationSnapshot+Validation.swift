extension ApplicationSnapshot {
  struct NativeSnapshot: Codable {
    let identity: ApplicationProcessIdentity
    let identifier: ApplicationIdentifier?
    let displayName: String?
    let terminated: Bool

    var snapshot: ApplicationSnapshot {
      ApplicationSnapshot(
        identity: identity, identifier: identifier, displayName: displayName,
        isTerminated: terminated)
    }
  }
  var nativeSnapshot: NativeSnapshot {
    NativeSnapshot(
      identity: identity, identifier: identifier, displayName: displayName, terminated: isTerminated
    )
  }
  /// Validates recorded metadata against a fresh native snapshot in Rust.
  public func validationError(against actual: Self) throws -> ApplicationTargetValidationError? {
    struct Input: Encodable {
      let expected: NativeSnapshot
      let actual: NativeSnapshot
    }
    return try NativeCore.query(
      2, Input(expected: nativeSnapshot, actual: actual.nativeSnapshot))
  }
}
