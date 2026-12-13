// swift-tools-version: 6.3
import PackageDescription

let frameworkRelease = "https://github.com/naviapps/desktop-applications/releases/download/v0.1.0"
let frameworkModule = "CDesktopApplications"
let nativeFramework: Target =
  Context.environment["SDK_TOOLING_LOCAL_FRAMEWORKS"] == "1"
  ? .binaryTarget(name: frameworkModule, path: "Artifacts/\(frameworkModule).xcframework")
  : .binaryTarget(
    name: frameworkModule,
    url: "\(frameworkRelease)/\(frameworkModule).xcframework.zip",
    checksum: "35cbee27657596ba5e76eebc41e6cf6ad1ecc68a9b5b46f11f1c146269252e69")

let package = Package(
  name: "DesktopApplications",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "DesktopApplications", targets: ["DesktopApplications"]),
    .library(name: "DesktopApplicationsMacOS", targets: ["DesktopApplicationsMacOS"]),
  ],
  targets: [
    nativeFramework,
    .target(name: "DesktopApplications", dependencies: ["CDesktopApplications"]),
    .target(name: "DesktopApplicationsMacOS", dependencies: ["DesktopApplications"]),
    .testTarget(name: "DesktopApplicationsTests", dependencies: ["DesktopApplications"]),
    .testTarget(
      name: "DesktopApplicationsMacOSTests",
      dependencies: ["DesktopApplicationsMacOS", "DesktopApplications"]),
  ]
)
