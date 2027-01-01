import Foundation

/// The settings the app starts the SDK with.
public struct AdtoConfig: Sendable {
  /// An SDK key (`adto_pub_…`) from the dashboard, Settings, SDK keys. Never
  /// ship the account key (`adto_…`): it can delete links.
  public var apiKey: String

  /// Whether collection starts enabled. With false the SDK sends nothing until
  /// `setEnabled(true)`. A choice made with `setEnabled` wins on later launches.
  public var enabled: Bool

  /// The API's address. Nil: AdTo's own, `https://api.adto.app`. With `http://`
  /// the SDK starts only for a server on your own computer (`localhost`).
  public var baseUrl: String?

  /// The domain under which each account has its links
  /// (`<username>.<linkRootDomain>/<slug>`). Nil: `adto.app`, or the host of
  /// `baseUrl` when that is set.
  public var linkRootDomain: String?

  /// The account's own link domains, such as `go.yourbrand.com`. The SDK also
  /// learns the active one from the server; listed here, a link works before the
  /// server's first answer too.
  public var linkDomains: [String]

  /// What this app collects. Nil: the defaults, see `AdtoCollection`. A set is
  /// exact: what it leaves out is never collected, whatever the dashboard says.
  public var collect: Set<AdtoCollection>?

  /// Reads the advertising id (IDFA) for the registration of the install. Pass
  /// `AdtoAdId.provider` from the product `AdtoAdId` of this package. Nil: none is read or
  /// sent. AdtoSDK itself never reads it.
  ///
  /// It is asked only while collection is on, at each try to register the install, and has
  /// 1.5 seconds. An error counts as no id. The id goes with the registration only: start with
  /// `enabled: false`, ask the user for permission, and then call `setEnabled(true)`.
  public var advertisingIdProvider: AdtoAdvertisingIdProvider?

  /// Keeps the device id in the Keychain, so it is the same after a reinstall.
  /// With false it changes with each reinstall. Only counts when the device tier
  /// is collected.
  public var persistDeviceId: Bool

  /// The environment `apiKey` should belong to. A check, not a switch:
  /// `diagnostics()` warns when the key belongs to the other one.
  public var environment: AdtoEnvironment?

  /// Prints what the SDK does. Warnings are printed in any case.
  public var debugLogging: Bool

  public init(apiKey: String, enabled: Bool = true) {
    self.apiKey = apiKey
    self.enabled = enabled
    baseUrl = nil
    linkRootDomain = nil
    linkDomains = []
    collect = nil
    advertisingIdProvider = nil
    persistDeviceId = true
    environment = nil
    debugLogging = false
  }
}

/// What the SDK may collect.
public enum AdtoCollection: Sendable {
  /// A device id, the model, screen, network type and display settings. On by
  /// default.
  case deviceTier
  /// An AdTo link that the user copied before the install, read at each launch
  /// until the install is registered. iOS may ask the user. By default as set in
  /// the dashboard, else on.
  case pasteboard
  /// The Apple Ads attribution token, which tells which Apple Ads campaign brought the
  /// install. No question to the user and no advertising id. By default as set in the
  /// dashboard (Integrations → Apple Ads), else on. In the App Store privacy answers it is
  /// Advertising Data.
  ///
  /// To prevent the SDK from reading or sending it even on the first launch, set a
  /// `collect` list without it. The dashboard switch takes effect once the SDK receives the
  /// setting. Before then, the SDK may send a token, which the server discards when the
  /// switch is off. By default only a new install sends one; a phone that had the app
  /// before does so only when `collect` names it.
  case appleSearchAdsToken
  /// The advertising id (IDFA) from `AdtoConfig.advertisingIdProvider`. Without a provider
  /// this does nothing; with one it is on by default. In the App Store privacy answers it is
  /// a Device ID, linked to the user and used for tracking.
  case adId
  /// The first conversion value of a new install, 0, without which Apple sends you no copies of
  /// its reports about ads (SKAdNetwork, AdAttributionKit). By default as set in the dashboard,
  /// else on. It reads nothing about the user and is one call to iOS, not a request to AdTo.
  ///
  /// It happens once, only when the app's Info.plist has
  /// `NSAdvertisingAttributionReportEndpoint` or `AttributionCopyEndpoint`, only for a new
  /// install of at most 60 days, and only while collection is on. A later `setEnabled(false)`
  /// does not take it back.
  ///
  /// Next to another SDK that sets conversion values, such as Adjust's or Meta's, this one
  /// leaves it to the other. **A `collect` list with this value sets it all the same, and its 0
  /// can replace a value of the other SDK.** So name it next to one only when the SKAdNetwork
  /// part of that SDK is off. It does not go before the dashboard: off there is off.
  case appleAdReports
}

/// An advertising id, as `AdtoConfig.advertisingIdProvider` gives it.
public struct AdtoAdvertisingId: Sendable, Equatable {
  /// The IDFA. Nil when `limited`.
  public var id: String?

  /// The user has not allowed tracking. Then the SDK sends no id, only that it is limited. A
  /// blank id and one of zeros count as limited too.
  public var limited: Bool

  public init(id: String? = nil, limited: Bool = false) {
    self.id = id
    self.limited = limited
  }

  /// What may be sent of it. Blank or all zeros is what there is without the user's permission,
  /// so it counts as limited, whatever `limited` says.
  package var sendable: AdtoAdvertisingId {
    let id = id?.trimmingCharacters(in: .whitespacesAndNewlines)
    if limited || id?.allSatisfy({ $0 == "0" || $0 == "-" }) == true { return AdtoAdvertisingId(limited: true) }
    return AdtoAdvertisingId(id: id)
  }
}

/// Reads the advertising id. Nil when there is nothing to say about it.
public typealias AdtoAdvertisingIdProvider = @Sendable () async throws -> AdtoAdvertisingId?

/// Which of an account's two environments a key belongs to.
public enum AdtoEnvironment: Sendable {
  /// The account itself.
  case live
  /// Its test environment. What a key of it reports stays out of the live
  /// numbers.
  case test
}

extension AdtoConfig {
  static let defaultBaseUrl = "https://api.adto.app"
  static let defaultLinkRootDomain = "adto.app"

  /// Without slashes at the end.
  var effectiveBaseUrl: String {
    let url = Self.trimmed(baseUrl, end: "/")
    return url.isEmpty ? Self.defaultBaseUrl : url
  }

  /// Whether the key and the ids would go through the network for all to read. A
  /// server on the developer's own computer needs no TLS.
  var isUnprotected: Bool {
    let url = effectiveBaseUrl.lowercased()
    if url.hasPrefix("https://") { return false }
    return !url.hasPrefix("http://") || !["localhost", "127.0.0.1", "::1"].contains(UrlParts(url)?.host)
  }

  /// Nil: the host of the API.
  var effectiveLinkRootDomain: String? {
    let domain = Self.trimmed(linkRootDomain, end: ".")
    if !domain.isEmpty { return domain }
    return Self.trimmed(baseUrl, end: "/").isEmpty ? Self.defaultLinkRootDomain : nil
  }

  private static func trimmed(_ text: String?, end: Character) -> String {
    var text = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    while text.last == end { text.removeLast() }
    return text
  }

  var collectsDeviceTier: Bool { collect?.contains(.deviceTier) ?? true }
  /// Also needs a provider.
  var collectsAdId: Bool { advertisingIdProvider != nil && collect?.contains(.adId) ?? true }
  /// Nil leaves it to the dashboard, and then to the default, which is on.
  var appleAdsSetting: Bool? { collect?.contains(.appleSearchAdsToken) }
  /// Nil when the app has no list. False is never. True goes before the other SDKs in the app, not
  /// before the dashboard.
  var appleAdReportsSetting: Bool? { collect?.contains(.appleAdReports) }
  /// Nil leaves it to the dashboard, and then to the default, which is on.
  var pasteboardSetting: Bool? { collect?.contains(.pasteboard) }
}
