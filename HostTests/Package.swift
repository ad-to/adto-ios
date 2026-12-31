// swift-tools-version: 6.2
import PackageDescription

// The tests that need no iPhone, run on the Mac in seconds:
//
//   swift test --package-path HostTests
//
// The SDK itself needs UIKit, so the main package can't be built for macOS.
// This one compiles the same files through symlinks: no copy to keep up to
// date. Code that needs UIKit is inside `#if canImport(UIKit)` and is tested
// in TestApp.
let package = Package(
  name: "HostTests",
  platforms: [.macOS(.v13)],
  targets: [
    // The two shared files without UIKit. The name is the one that their
    // copied tests import.
    .target(name: "AdtoInstall", swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(
      name: "AdtoInstallTests", dependencies: ["AdtoInstall"], swiftSettings: [.swiftLanguageMode(.v5)]),
    // The manifests are tested as files, and packed by the main package.
    .target(name: "AdtoSDK", exclude: ["PrivacyInfo.xcprivacy"]),
    .testTarget(name: "AdtoSDKTests", dependencies: ["AdtoSDK"]),
    .target(name: "AdtoAdId", dependencies: ["AdtoSDK"], exclude: ["PrivacyInfo.xcprivacy"]),
    .testTarget(name: "AdtoAdIdTests", dependencies: ["AdtoAdId"]),
  ],
  swiftLanguageModes: [.v6]
)
