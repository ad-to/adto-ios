// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "adto-ios",
  platforms: [.iOS(.v15)],
  products: [
    .library(name: "AdtoSDK", targets: ["AdtoSDK"])
  ],
  targets: [
    // The files every AdTo SDK shares as source, in Swift 5 mode because they
    // are copied byte for byte and can't be changed here.
    .target(
      name: "AdtoShared",
      resources: [.process("Copied/PrivacyInfo.xcprivacy")],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(name: "AdtoSDK", dependencies: ["AdtoShared"]),
  ],
  swiftLanguageModes: [.v6]
)
