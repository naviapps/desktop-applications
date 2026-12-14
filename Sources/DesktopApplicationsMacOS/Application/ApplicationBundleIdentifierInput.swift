import DesktopApplications

enum ApplicationBundleIdentifierInput {
  static func trimmedNonEmpty(_ value: String) -> String? {
    try? ApplicationIdentifier(kind: .bundle, value: value).value
  }

  static func identifier(in info: [String: Any]) -> String? {
    (info["CFBundleIdentifier"] as? String).flatMap(trimmedNonEmpty)
  }
}
