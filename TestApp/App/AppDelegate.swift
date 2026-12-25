import AdtoSDK
import UIKit

enum Start {
  /// No address on the internet ends in `.invalid`, so whatever a test does,
  /// nothing reaches a server.
  static let config: AdtoConfig = {
    var config = AdtoConfig(apiKey: "adto_pub_testapp", enabled: false)
    config.baseUrl = "https://api.testapp.invalid"
    config.linkRootDomain = "testapp.invalid"
    config.linkDomains = ["go.testapp.invalid"]
    config.collect = [.deviceTier, .pasteboard, .appleSearchAdsToken]
    config.persistDeviceId = true
    config.environment = .test
    config.debugLogging = true
    return config
  }()
}

/// The start of an app without SwiftUI. Here it comes second, so the SDK
/// ignores it and says so in `diagnostics()`.
final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(
    _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    Adto.shared.initialize(Start.config)
    return true
  }

  func application(
    _ application: UIApplication, configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
    configuration.delegateClass = SceneDelegate.self
    return configuration
  }
}

/// How an app without SwiftUI passes its links on.
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
  @MainActor static private(set) var hasConnected = false

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    Self.hasConnected = true
    Adto.shared.receive(options)
  }

  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    Adto.shared.receive(userActivity)
  }

  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    Adto.shared.receive(contexts)
  }
}
