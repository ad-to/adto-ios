// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "adto-ios",
  platforms: [.iOS(.v15)],
  products: [
    .library(name: "AdtoSDK", targets: ["AdtoSDK"]),
    // The advertising id, for the apps that want it. Only this one links Apple's
    // frameworks for it and says "used for tracking" in its privacy manifest.
    .library(name: "AdtoAdId", targets: ["AdtoAdId"]),
  ],
  targets: [
    // The files every AdTo SDK shares as source, in Swift 5 mode because they
    // are copied byte for byte and can't be changed here.
    .target(
      name: "AdtoShared",
      resources: [.process("Copied/PrivacyInfo.xcprivacy")],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(name: "AdtoSDK", dependencies: ["AdtoShared"], resources: [.process("PrivacyInfo.xcprivacy")]),
    .target(
      name: "AdtoAdId",
      dependencies: ["AdtoSDK"],
      resources: [.process("PrivacyInfo.xcprivacy")],
      linkerSettings: [.linkedFramework("AdSupport"), .linkedFramework("AppTrackingTransparency")]
    ),
  ],
  swiftLanguageModes: [.v6]
)
