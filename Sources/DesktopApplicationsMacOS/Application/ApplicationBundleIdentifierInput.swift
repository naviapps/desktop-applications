import DesktopApplications

enum ApplicationBundleIdentifierInput {
  static func trimmedNonEmpty(_ value: String) -> String? {
    try? ApplicationIdentifier(kind: .bundle, value: value).value
  }
}
