import Foundation

/// What the server says about this install.
public struct AdtoInstall: Sendable, Equatable {
  /// A link brought the install, and it is sure enough to count. Then
  /// `matchConfidence` is `guaranteed` or `high`.
  public let matched: Bool
  /// `organic` or `non-organic`.
  public let type: String
  /// How the link was found: `referrer`, `clipboard` or `fingerprint`.
  public let matchSource: String?
  /// Which store or network named the link, when `matchSource` is `referrer`.
  public let referrerSource: String?
  /// `guaranteed`, `high`, `medium` or `low`.
  public let matchConfidence: String?
  /// The fraud rules this install broke. Usually empty.
  public let fraudFlags: [String]
  public let username: String?
  public let slug: String?
  /// The server's id of this install.
  public let installId: String?
  /// When the link was tapped.
  public let clickedAt: Date?
  /// The link that brought the install.
  public let link: AdtoInstallLink?
  /// The data that was saved with the link.
  public let customParameters: [String: AdtoValue]?
  /// What the address of the tapped link carried.
  public let clickParams: AdtoClickParams?
  /// The place in the app that the tapped link named, such as `voucher?code=X`.
  public let deepLink: String?
  /// Where to take a new user. Also there when the match is too unsure to
  /// count, so `matched` can be false.
  public let routing: AdtoDeferredRoute?
  /// The server had this install already and repeats its answer.
  public let replayed: Bool
  /// The device had the app before.
  public let isReinstall: Bool
  /// What the SDK reported: `install`, `reinstall` or `update`.
  public let installState: String?
  /// What it counts as in the reports. A reinstall after a long time counts as
  /// `install`, while `isReinstall` stays true.
  public let countedAs: String?
  /// After a late signal: `upgraded`, `unchanged` or `rejected`.
  public let claim: String?
  /// Why a late signal changed nothing, such as `click_reuse`.
  public let claimReason: String?
  /// Apple's answer, when the app collects the Apple Ads token.
  public let appleSearchAds: AdtoAppleSearchAds?
  /// Which ad network has the install. Nil when none was asked.
  public let network: AdtoAdNetwork?
  /// The last link that opened the app after the install.
  public let lastOpen: AdtoAppOpen?

  init(
    matched: Bool, type: String, matchSource: String? = nil, referrerSource: String? = nil,
    matchConfidence: String? = nil, fraudFlags: [String] = [], username: String? = nil, slug: String? = nil,
    installId: String? = nil, clickedAt: Date? = nil, link: AdtoInstallLink? = nil,
    customParameters: [String: AdtoValue]? = nil, clickParams: AdtoClickParams? = nil, deepLink: String? = nil,
    routing: AdtoDeferredRoute? = nil, replayed: Bool = false, isReinstall: Bool = false, installState: String? = nil,
    countedAs: String? = nil, claim: String? = nil, claimReason: String? = nil,
    appleSearchAds: AdtoAppleSearchAds? = nil, network: AdtoAdNetwork? = nil, lastOpen: AdtoAppOpen? = nil
  ) {
    self.matched = matched
    self.type = type
    self.matchSource = matchSource
    self.referrerSource = referrerSource
    self.matchConfidence = matchConfidence
    self.fraudFlags = fraudFlags
    self.username = username
    self.slug = slug
    self.installId = installId
    self.clickedAt = clickedAt
    self.link = link
    self.customParameters = customParameters
    self.clickParams = clickParams
    self.deepLink = deepLink
    self.routing = routing
    self.replayed = replayed
    self.isReinstall = isReinstall
    self.installState = installState
    self.countedAs = countedAs
    self.claim = claim
    self.claimReason = claimReason
    self.appleSearchAds = appleSearchAds
    self.network = network
    self.lastOpen = lastOpen
  }
}

/// The link that brought an install.
public struct AdtoInstallLink: Sendable, Equatable {
  public let slug: String
  /// The link's own web address. Nil: the app's.
  public let target: String?
  public let url: String
  public let createdAt: Date
  public let metadata: [String: AdtoValue]?
  /// The customer who invited this user. For showing "Invited by"; give rewards
  /// on the server, with the `referral.converted` webhook.
  public let referrerCustomerId: String?

  init(
    slug: String, target: String?, url: String, createdAt: Date, metadata: [String: AdtoValue]? = nil,
    referrerCustomerId: String? = nil
  ) {
    self.slug = slug
    self.target = target
    self.url = url
    self.createdAt = createdAt
    self.metadata = metadata
    self.referrerCustomerId = referrerCustomerId
  }
}

/// Where to take a new user.
public struct AdtoDeferredRoute: Sendable, Equatable {
  public let username: String?
  public let slug: String?
  /// The place in the app, such as `voucher?code=X`.
  public let deepLink: String?
  public let clickParams: AdtoClickParams?
  /// `guaranteed`, `high` or `medium`.
  public let confidence: String?
  public let clickedAt: Date?

  init(
    username: String? = nil, slug: String? = nil, deepLink: String? = nil, clickParams: AdtoClickParams? = nil,
    confidence: String? = nil, clickedAt: Date? = nil
  ) {
    self.username = username
    self.slug = slug
    self.deepLink = deepLink
    self.clickParams = clickParams
    self.confidence = confidence
    self.clickedAt = clickedAt
  }
}

/// A link that opened the installed app.
public struct AdtoAppOpen: Sendable, Equatable {
  public let username: String
  public let slug: String
  public let clickId: String?
  public let openedAt: Date

  init(username: String, slug: String, clickId: String? = nil, openedAt: Date) {
    self.username = username
    self.slug = slug
    self.clickId = clickId
    self.openedAt = openedAt
  }
}

/// Apple's answer about an install. The ids are those of the Apple Ads reports.
public struct AdtoAppleSearchAds: Sendable, Equatable {
  /// `pending` until Apple has answered, then `resolved`, `no_attribution`,
  /// `invalid` or `expired`.
  public let status: String
  /// Whether an ad led to the install. Nil until Apple has answered.
  public let attribution: Bool?
  public let resolvedAt: Date?
  public let orgId: Int?
  public let campaignId: Int?
  public let adGroupId: Int?
  public let keywordId: Int?
  public let adId: Int?
  /// `Download`, `Redownload` or `PreOrder`.
  public let conversionType: String?
  /// `Click` or `Impression`.
  public let claimType: String?
  /// As Apple writes it, such as `2026-10-08T17:17Z`.
  public let clickDate: String?
  public let impressionDate: String?
  public let countryOrRegion: String?
  public let supplyPlacement: String?

  init(
    status: String, attribution: Bool? = nil, resolvedAt: Date? = nil, orgId: Int? = nil, campaignId: Int? = nil,
    adGroupId: Int? = nil, keywordId: Int? = nil, adId: Int? = nil, conversionType: String? = nil,
    claimType: String? = nil, clickDate: String? = nil, impressionDate: String? = nil, countryOrRegion: String? = nil,
    supplyPlacement: String? = nil
  ) {
    self.status = status
    self.attribution = attribution
    self.resolvedAt = resolvedAt
    self.orgId = orgId
    self.campaignId = campaignId
    self.adGroupId = adGroupId
    self.keywordId = keywordId
    self.adId = adId
    self.conversionType = conversionType
    self.claimType = claimType
    self.clickDate = clickDate
    self.impressionDate = impressionDate
    self.countryOrRegion = countryOrRegion
    self.supplyPlacement = supplyPlacement
  }
}

/// Which ad network has the install.
public struct AdtoAdNetwork: Sendable, Equatable {
  /// `pending` until every network has answered, then `resolved`.
  public let status: String
  /// The ad. Nil when a link has the install, or nobody does.
  public let touch: AdtoAdNetworkTouch?

  init(status: String, touch: AdtoAdNetworkTouch? = nil) {
    self.status = status
    self.touch = touch
  }
}

/// The ad that led to an install. The ids are those of the network's reports.
public struct AdtoAdNetworkTouch: Sendable, Equatable {
  /// Such as `apple_ads` or `meta`.
  public let network: String
  /// `click` or `view`.
  public let kind: String
  public let touchedAt: Date?
  public let campaignId: String?
  public let campaignName: String?
  public let adGroupId: String?
  public let adGroupName: String?
  public let adId: String?
  public let adName: String?
  /// The app the ad was in, when the network says it.
  public let publisher: String?
  /// The place in that app.
  public let placement: String?
  /// The network's own id for this.
  public let claimId: String?

  init(
    network: String, kind: String, touchedAt: Date? = nil, campaignId: String? = nil, campaignName: String? = nil,
    adGroupId: String? = nil, adGroupName: String? = nil, adId: String? = nil, adName: String? = nil,
    publisher: String? = nil, placement: String? = nil, claimId: String? = nil
  ) {
    self.network = network
    self.kind = kind
    self.touchedAt = touchedAt
    self.campaignId = campaignId
    self.campaignName = campaignName
    self.adGroupId = adGroupId
    self.adGroupName = adGroupName
    self.adId = adId
    self.adName = adName
    self.publisher = publisher
    self.placement = placement
    self.claimId = claimId
  }
}
