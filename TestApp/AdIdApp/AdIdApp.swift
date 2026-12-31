import AdtoAdId
import AdtoSDK
import SwiftUI

/// An app with the product AdtoAdId, beside TestApp, which has only AdtoSDK. So the builds show
/// what each of the two leaves in an app. A plain `import`, so only what is public compiles here.
///
/// Its Info.plist has no `NSUserTrackingUsageDescription`: with it a test would wait for a user.
@main
struct AdIdApp: App {
  /// No address on the internet ends in `.invalid`, and collection stays off.
  static let config: AdtoConfig = {
    var config = AdtoConfig(apiKey: "adto_pub_testapp", enabled: false)
    config.baseUrl = "https://api.testapp.invalid"
    config.linkRootDomain = "testapp.invalid"
    config.collect = [.deviceTier, .adId]
    config.advertisingIdProvider = AdtoAdId.provider
    return config
  }()

  init() {
    Adto.shared.initialize(Self.config)
  }

  var body: some Scene {
    WindowGroup {
      Text("AdTo with the advertising id")
        .task { await AdtoAdId.requestTracking() }
    }
  }
}
