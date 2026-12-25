import Foundation

/// A link of the account.
public struct AdtoLink: Sendable, Equatable {
  public let id: String
  public let slug: String
  /// The link's own web address. Nil: the app's.
  public let target: String?
  /// The link itself, for sharing.
  public let url: String
  /// The app it belongs to. Nil: the account's first one.
  public let appId: String?
  public let clickCount: Int
  public let createdAt: Date
  public let updatedAt: Date?
  /// Your own data, which comes back with an install.
  public let metadata: [String: AdtoValue]?
  /// The title of the preview in chats. Nil: the app's.
  public let ogTitle: String?
  public let ogDescription: String?
  public let ogImageUrl: String?
  /// The place in the app, such as `products/42`.
  public let iosDeepLinkPath: String?
  public let androidDeepLinkPath: String?
  /// Where an iPhone without the app goes. Nil: the App Store.
  public let iosRedirectUrl: String?
  /// Where an Android phone without the app goes.
  public let androidRedirectUrl: String?
  /// Where a computer goes.
  public let fallbackUrl: String?
  /// Your own names for reports. The address of a tapped link can replace them.
  public let label: String?
  public let campaign: String?
  public let adgroup: String?
  public let creative: String?
  /// Of a referral link: the customer it belongs to.
  public let referrerCustomerId: String?
  /// Shows a page with a button to the App Store. Nil: as the app.
  public let iosTapToStore: Bool?
  /// Shows a page before the store. Nil: as the app.
  public let mobileInterstitial: Bool?
  /// Adds `adto_click` to the web address.
  public let appendClickId: Bool?
  /// Copies the parameters of a tapped link to the web address.
  public let forwardQuery: Bool?
  /// `dashboard`, `api`, `sdk` or `mcp`.
  public let createdVia: String?
  /// Other destinations by country or language. The first that fits counts.
  public let routingRules: [AdtoRoutingRule]?
  /// The template that fills what the link leaves open.
  public let templateId: String?
  public let utmSource: String?
  public let utmMedium: String?
  public let utmCampaign: String?
  public let utmTerm: String?
  public let utmContent: String?
  /// Your own id of the link.
  public let externalId: String?
  /// After this the link leads to `expiredUrl`, or to a page that says so.
  public let expiresAt: Date?
  public let expiredUrl: String?
  /// Paused since.
  public let disabledAt: Date?
  public let disabledReason: String?
  /// Put away in the dashboard. The link still works.
  public let archivedAt: Date?
  public let deletedAt: Date?

  init(
    id: String, slug: String, target: String? = nil, url: String, appId: String? = nil, clickCount: Int = 0,
    createdAt: Date, updatedAt: Date? = nil, metadata: [String: AdtoValue]? = nil, ogTitle: String? = nil,
    ogDescription: String? = nil, ogImageUrl: String? = nil, iosDeepLinkPath: String? = nil,
    androidDeepLinkPath: String? = nil, iosRedirectUrl: String? = nil, androidRedirectUrl: String? = nil,
    fallbackUrl: String? = nil, label: String? = nil, campaign: String? = nil, adgroup: String? = nil,
    creative: String? = nil, referrerCustomerId: String? = nil, iosTapToStore: Bool? = nil,
    mobileInterstitial: Bool? = nil, appendClickId: Bool? = nil, forwardQuery: Bool? = nil,
    createdVia: String? = nil, routingRules: [AdtoRoutingRule]? = nil, templateId: String? = nil,
    utmSource: String? = nil, utmMedium: String? = nil, utmCampaign: String? = nil, utmTerm: String? = nil,
    utmContent: String? = nil, externalId: String? = nil, expiresAt: Date? = nil, expiredUrl: String? = nil,
    disabledAt: Date? = nil, disabledReason: String? = nil, archivedAt: Date? = nil, deletedAt: Date? = nil
  ) {
    self.id = id
    self.slug = slug
    self.target = target
    self.url = url
    self.appId = appId
    self.clickCount = clickCount
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.metadata = metadata
    self.ogTitle = ogTitle
    self.ogDescription = ogDescription
    self.ogImageUrl = ogImageUrl
    self.iosDeepLinkPath = iosDeepLinkPath
    self.androidDeepLinkPath = androidDeepLinkPath
    self.iosRedirectUrl = iosRedirectUrl
    self.androidRedirectUrl = androidRedirectUrl
    self.fallbackUrl = fallbackUrl
    self.label = label
    self.campaign = campaign
    self.adgroup = adgroup
    self.creative = creative
    self.referrerCustomerId = referrerCustomerId
    self.iosTapToStore = iosTapToStore
    self.mobileInterstitial = mobileInterstitial
    self.appendClickId = appendClickId
    self.forwardQuery = forwardQuery
    self.createdVia = createdVia
    self.routingRules = routingRules
    self.templateId = templateId
    self.utmSource = utmSource
    self.utmMedium = utmMedium
    self.utmCampaign = utmCampaign
    self.utmTerm = utmTerm
    self.utmContent = utmContent
    self.externalId = externalId
    self.expiresAt = expiresAt
    self.expiredUrl = expiredUrl
    self.disabledAt = disabledAt
    self.disabledReason = disabledReason
    self.archivedAt = archivedAt
    self.deletedAt = deletedAt
  }
}

/// Another destination for taps from some countries or languages.
public struct AdtoRoutingRule: Sendable, Equatable {
  public let name: String?
  /// Two letters each, such as `DE`.
  public let countries: [String]?
  /// Such as `fr`.
  public let languages: [String]?
  /// The share of visitors it is for.
  public let percent: Int?
  public let startsAt: Date?
  public let endsAt: Date?
  public let target: String?
  public let iosRedirectUrl: String?
  public let androidRedirectUrl: String?
  public let fallbackUrl: String?
  public let iosDeepLinkPath: String?
  public let androidDeepLinkPath: String?

  init(
    name: String? = nil, countries: [String]? = nil, languages: [String]? = nil, percent: Int? = nil,
    startsAt: Date? = nil, endsAt: Date? = nil, target: String? = nil, iosRedirectUrl: String? = nil,
    androidRedirectUrl: String? = nil, fallbackUrl: String? = nil, iosDeepLinkPath: String? = nil,
    androidDeepLinkPath: String? = nil
  ) {
    self.name = name
    self.countries = countries
    self.languages = languages
    self.percent = percent
    self.startsAt = startsAt
    self.endsAt = endsAt
    self.target = target
    self.iosRedirectUrl = iosRedirectUrl
    self.androidRedirectUrl = androidRedirectUrl
    self.fallbackUrl = fallbackUrl
    self.iosDeepLinkPath = iosDeepLinkPath
    self.androidDeepLinkPath = androidDeepLinkPath
  }
}
