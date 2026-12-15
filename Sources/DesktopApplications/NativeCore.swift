import CDesktopApplications

enum NativeCore {
  static var isCompatible: Bool {
    desktop_applications_abi_version() == DESKTOP_APPLICATIONS_ABI_VERSION
  }

  static func requireABI() throws {
    guard isCompatible else { throw DesktopApplicationsError.nativeFailure }
  }
}
