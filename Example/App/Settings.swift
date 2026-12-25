import AdtoSDK
import Foundation

/// The values of `Local.xcconfig`, which Xcode puts into the Info.plist.
struct Settings {
  var key = ""
  var linkHost = ""
  var environment: AdtoEnvironment?

  static var fromInfoPlist: Settings {
    func value(_ name: String) -> String {
      (Bundle.main.object(forInfoDictionaryKey: name) as? String ?? "").trimmingCharacters(in: .whitespaces)
    }
    let environments: [String: AdtoEnvironment] = ["test": .test, "live": .live]
    return Settings(
      key: value("AdtoSdkKey"), linkHost: value("AdtoLinkHost"),
      environment: environments[value("AdtoEnvironment").lowercased()])
  }

  var config: AdtoConfig {
    var config = AdtoConfig(apiKey: key)
    config.environment = environment
    // Only needed for an account with its own link domain. A host under adto.app does no harm.
    config.linkDomains = linkHost.isEmpty ? [] : [linkHost]
    #if DEBUG
    config.debugLogging = true
    #endif
    return config
  }
}
