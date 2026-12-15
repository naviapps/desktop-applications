import CDesktopApplications

/// A lookup key in its OS namespace. Identifiers never imply process identity.
public struct ApplicationIdentifier: Sendable, Equatable, Hashable, Codable {
  public enum Kind: String, Sendable, Codable { case bundle, executable, appUserModel }
  public let kind: Kind
  public let value: String

  public init(kind: Kind, value: String) throws {
    try NativeCore.requireABI()
    let recorded = Self(recordedKind: kind, value: value)
    let normalized = try recorded.withNativeIdentifier { identifier in
      let range = desktop_applications_normalize_identifier(identifier)
      switch range.status {
      case DesktopApplicationsValidationStatus_InvalidIdentifier:
        throw DesktopApplicationsError.invalidInput("InvalidIdentifier")
      case DesktopApplicationsValidationStatus_Success:
        let count = identifier.value.length
        guard range.offset >= 0, range.length > 0, range.offset <= count,
          range.length <= count - range.offset, let data = identifier.value.data
        else { throw DesktopApplicationsError.nativeFailure }
        if range.length == count { return value }
        return String(
          decoding: UnsafeBufferPointer(
            start: data.advanced(by: range.offset), count: range.length),
          as: UTF8.self)
      default:
        throw DesktopApplicationsError.nativeFailure
      }
    }
    self.init(recordedKind: kind, value: normalized)
  }

  package init(recordedKind: Kind, value: String) {
    kind = recordedKind
    self.value = value
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.kind == rhs.kind && lhs.value.utf8.elementsEqual(rhs.value.utf8)
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(kind)
    hasher.combineUTF8(value)
  }

  func withNativeIdentifier<Result>(
    _ body: (DesktopApplicationsResourceIdentifier) throws -> Result
  ) rethrows -> Result {
    let nativeKind: UInt32 =
      switch kind {
      case .bundle: 0
      case .executable: 1
      case .appUserModel: 2
      }
    return try withNativeText(value) {
      try body(DesktopApplicationsResourceIdentifier(kind: nativeKind, value: $0))
    }
  }
}

func withNativeText<Result>(
  _ text: String, _ body: (DesktopApplicationsResourceText) throws -> Result
) rethrows -> Result {
  var text = text
  return try text.withUTF8 {
    try body(DesktopApplicationsResourceText(data: $0.baseAddress, length: $0.count))
  }
}

extension Hasher {
  // Keep Swift identity keys in the same byte namespace as the Rust core.
  mutating func combineUTF8(_ value: String) {
    var value = value
    value.withUTF8 { bytes in
      combine(bytes.count)
      combine(bytes: UnsafeRawBufferPointer(bytes))
    }
  }
}
