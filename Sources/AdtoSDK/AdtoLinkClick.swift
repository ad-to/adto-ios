import Foundation

/// A link that opened the app, or that the app passed to `handleUrl`.
public struct AdtoLinkClick: Sendable, Equatable {
  /// The whole link as it came. A path of the app's own is in it unchanged.
  public let originalUrl: String
  public let slug: String
  /// Empty when a link of the account's own domain came before the SDK knew
  /// the account.
  public let username: String
  /// On the phone's clock.
  public let receivedAt: Date
  /// Why the link could not be read, if it could not.
  public let error: AdtoError?
  /// Where the link leads. Nil when the server did not answer in time, or when
  /// collection is off.
  public let linkResolution: AdtoLinkResolution?
  /// The app passed it to `handleUrl`.
  public let inApp: Bool

  /// Whether `linkResolution` is there.
  public var isResolved: Bool { linkResolution != nil && error == nil }

  /// The `adto_*` values and the other parameters in the link itself. Nil when
  /// it has none.
  public var clickParams: AdtoClickParams? { AdtoClickParams(url: originalUrl) }

  init(
    originalUrl: String, slug: String, username: String, receivedAt: Date, error: AdtoError? = nil,
    linkResolution: AdtoLinkResolution? = nil, inApp: Bool = false
  ) {
    self.originalUrl = originalUrl
    self.slug = slug
    self.username = username
    self.receivedAt = receivedAt
    self.error = error
    self.linkResolution = linkResolution
    self.inApp = inApp
  }
}

/// Where a link leads.
public struct AdtoLinkResolution: Sendable, Equatable {
  public let id: String
  public let slug: String
  /// The link's own web address. Nil: the app's.
  public let target: String?
  /// The link itself.
  public let url: String
  /// `permanent` or `temporary`.
  public let type: String
  public let createdAt: Date
  /// Only of a permanent link.
  public let clickCount: Int?
  public let expiresAt: Date?
  /// Only of a temporary link.
  public let ttlSeconds: Int?
  /// The data that was saved with the link.
  public let metadata: [String: AdtoValue]?
  /// The place in the app, such as `products/42`.
  public let iosDeepLinkPath: String?
  public let androidDeepLinkPath: String?

  /// The place in the app to open: the one for iOS, else the one for Android.
  public var deepLinkPath: String? { iosDeepLinkPath ?? androidDeepLinkPath }

  init(
    id: String, slug: String, target: String?, url: String, type: String, createdAt: Date, clickCount: Int? = nil,
    expiresAt: Date? = nil, ttlSeconds: Int? = nil, metadata: [String: AdtoValue]? = nil,
    iosDeepLinkPath: String? = nil, androidDeepLinkPath: String? = nil
  ) {
    self.id = id
    self.slug = slug
    self.target = target
    self.url = url
    self.type = type
    self.createdAt = createdAt
    self.clickCount = clickCount
    self.expiresAt = expiresAt
    self.ttlSeconds = ttlSeconds
    self.metadata = metadata
    self.iosDeepLinkPath = iosDeepLinkPath
    self.androidDeepLinkPath = androidDeepLinkPath
  }
}

/// What the address of a tapped link carried.
public struct AdtoClickParams: Sendable, Equatable {
  /// `adto_deeplink`: a place in the app, such as `voucher?code=X`.
  public let deepLink: String?
  /// `adto_label`
  public let label: String?
  /// `adto_campaign`
  public let campaign: String?
  /// `adto_adgroup`
  public let adgroup: String?
  /// `adto_creative`
  public let creative: String?
  /// `adto_tracker`
  public let tracker: String?
  /// The link's other parameters, which survive the install:
  /// `?product=camera` gives `["product": "camera"]`. Without `utm_*`. At most
  /// 20 of them and 2 KB; a value over 256 characters is left out.
  public let query: [String: String]?

  init(
    deepLink: String? = nil, label: String? = nil, campaign: String? = nil, adgroup: String? = nil,
    creative: String? = nil, tracker: String? = nil, query: [String: String]? = nil
  ) {
    self.deepLink = deepLink
    self.label = label
    self.campaign = campaign
    self.adgroup = adgroup
    self.creative = creative
    self.tracker = tracker
    self.query = query
  }
}

extension AdtoClickParams {
  /// Nil when the link has none.
  init?(url: String) {
    guard let parts = UrlParts(url) else { return nil }
    func value(_ name: String) -> String? {
      let value = parts.query("adto_\(name)")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return value.isEmpty ? nil : value
    }
    self.init(
      deepLink: value("deeplink"), label: value("label"), campaign: value("campaign"), adgroup: value("adgroup"),
      creative: value("creative"), tracker: value("tracker"), query: Self.ownQuery(of: parts))
    if self == AdtoClickParams() { return nil }
  }

  /// The rules the server has for the same link after an install, so the app
  /// gets the same values from both: pairs in the order of the link, each key
  /// at its first valid value, and the limits on the pairs as they are written.
  private static func ownQuery(of parts: UrlParts) -> [String: String]? {
    var values: [String: String] = [:]
    var size = 2  // {}
    for (key, value) in parts.queryPairs {
      if values.count >= 20 { break }
      let lower = key.lowercased()
      if key.isEmpty || lower.hasPrefix("adto_") || lower.hasPrefix("utm_") { continue }
      if ["_ch", "_ipad", "_ref"].contains(lower) || values[key] != nil { continue }
      if key.utf16.count > 64 || value.utf16.count > 256 || hasControlCharacter(key + value) { continue }
      // As JSON: "key":"value", and a comma from the second on.
      let added = Json.string(key).text.utf16.count + Json.string(value).text.utf16.count + (values.isEmpty ? 1 : 2)
      if size + added > 2048 { break }
      values[key] = value
      size += added
    }
    return values.isEmpty ? nil : values
  }

  private static func hasControlCharacter(_ text: String) -> Bool {
    text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }
}
