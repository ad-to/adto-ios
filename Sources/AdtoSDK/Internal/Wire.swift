import Foundation

// How the server's answers become the public types. A value that is missing or
// of another type is nil, so a newer server never breaks an older app. Only
// without what makes a link a link there is none.

extension JsonObject {
  fileprivate func text(_ key: String) -> String? { self[key]?.string }
  fileprivate func flag(_ key: String) -> Bool? { self[key]?.bool }
  fileprivate func count(_ key: String) -> Int? { self[key]?.int.flatMap { Int(exactly: $0) } }
  fileprivate func time(_ key: String) -> Date? { IsoTime.date(self[key]?.string) }
  fileprivate func data(_ key: String) -> [String: AdtoValue]? { self[key]?.object?.values }
  fileprivate func texts(_ key: String) -> [String]? { self[key]?.array?.compactMap(\.string) }

  /// Without empty texts.
  fileprivate func filled(_ key: String) -> String? {
    text(key).flatMap { $0.isEmpty ? nil : $0 }
  }
}

extension AdtoLink {
  init?(_ json: JsonObject) {
    guard let slug = json.text("slug"), let url = json.text("url"), let createdAt = json.time("created_at") else {
      return nil
    }
    self.init(
      id: json.text("id") ?? "", slug: slug, target: json.text("target"), url: url, appId: json.text("app_id"),
      clickCount: json.count("click_count") ?? 0, createdAt: createdAt, updatedAt: json.time("updated_at"),
      metadata: json.data("metadata"), ogTitle: json.text("og_title"), ogDescription: json.text("og_description"),
      ogImageUrl: json.text("og_image_url"), iosDeepLinkPath: json.text("ios_deep_link_path"),
      androidDeepLinkPath: json.text("android_deep_link_path"), iosRedirectUrl: json.text("ios_redirect_url"),
      androidRedirectUrl: json.text("android_redirect_url"), fallbackUrl: json.text("fallback_url"),
      label: json.text("label"), campaign: json.text("campaign"), adgroup: json.text("adgroup"),
      creative: json.text("creative"), referrerCustomerId: json.text("referrer_customer_id"),
      iosTapToStore: json.flag("ios_tap_to_store"), mobileInterstitial: json.flag("mobile_interstitial"),
      appendClickId: json.flag("append_click_id"), forwardQuery: json.flag("forward_query"),
      createdVia: json.text("created_via"),
      templateId: json.text("template_id"), utmSource: json.text("utm_source"), utmMedium: json.text("utm_medium"),
      utmCampaign: json.text("utm_campaign"), utmTerm: json.text("utm_term"), utmContent: json.text("utm_content"),
      externalId: json.text("external_id"), expiresAt: json.time("expires_at"), expiredUrl: json.text("expired_url"),
      disabledAt: json.time("disabled_at"), disabledReason: json.text("disabled_reason"),
      archivedAt: json.time("archived_at"), deletedAt: json.time("deleted_at"))
  }
}

extension AdtoLinkResolution {
  init?(_ json: JsonObject) {
    guard let slug = json.text("slug"), let url = json.text("url"), let createdAt = json.time("created_at") else {
      return nil
    }
    self.init(
      id: json.text("id") ?? "", slug: slug, target: json.text("target"), url: url,
      type: json.text("type") ?? "permanent", createdAt: createdAt, clickCount: json.count("click_count"),
      expiresAt: json.time("expires_at"), ttlSeconds: json.count("ttl_seconds"), metadata: json.data("metadata"),
      iosDeepLinkPath: json.text("ios_deep_link_path"), androidDeepLinkPath: json.text("android_deep_link_path"))
  }
}

extension AdtoInstall {
  init(_ json: JsonObject) {
    let matched = json.flag("matched") ?? false
    self.init(
      matched: matched, type: json.text("type") ?? (matched ? "non-organic" : "organic"),
      matchSource: json.text("match_source"), referrerSource: json.text("referrer_source"),
      matchConfidence: json.text("match_confidence"), fraudFlags: json.texts("fraud_flags") ?? [],
      username: json.text("username"), slug: json.text("slug"), installId: json.text("install_id"),
      clickedAt: json.time("clicked_at"), link: json["link"]?.object.flatMap { AdtoInstallLink($0) },
      customParameters: json.data("custom_params"),
      clickParams: json["click_params"]?.object.map { AdtoClickParams($0) }, deepLink: json.text("deep_link"),
      routing: json["routing"]?.object.map { AdtoDeferredRoute($0) }, replayed: json.flag("replayed") ?? false,
      isReinstall: json.flag("is_reinstall") ?? false, installState: json.text("install_state"),
      countedAs: json.text("counted_as"), claim: json.text("claim"), claimReason: json.text("claim_reason"),
      appleSearchAds: json["apple_search_ads"]?.object.map { AdtoAppleSearchAds($0) },
      network: json["network"]?.object.map { AdtoAdNetwork($0) },
      lastOpen: json["last_open"]?.object.flatMap { AdtoAppOpen($0) })
  }
}

extension AdtoInstallLink {
  init?(_ json: JsonObject) {
    guard let slug = json.text("slug"), let url = json.text("url"), let createdAt = json.time("created_at") else {
      return nil
    }
    self.init(
      slug: slug, target: json.text("target"), url: url, createdAt: createdAt, metadata: json.data("metadata"),
      referrerCustomerId: json.text("referrer_customer_id"))
  }
}

extension AdtoDeferredRoute {
  init(_ json: JsonObject) {
    self.init(
      username: json.text("username"), slug: json.text("slug"), deepLink: json.text("deep_link"),
      clickParams: json["click_params"]?.object.map { AdtoClickParams($0) }, confidence: json.text("confidence"),
      clickedAt: json.time("clicked_at"))
  }
}

extension AdtoClickParams {
  init(_ json: JsonObject) {
    let query = json["query"]?.object?.pairs.compactMap { pair in pair.value.string.map { (pair.key, $0) } } ?? []
    self.init(
      deepLink: json.text("deep_link"), label: json.text("label"), campaign: json.text("campaign"),
      adgroup: json.text("adgroup"), creative: json.text("creative"), tracker: json.text("tracker"),
      query: query.isEmpty ? nil : Dictionary(query) { _, last in last })
  }
}

extension AdtoAppOpen {
  init?(_ json: JsonObject) {
    guard let username = json.text("username"), let slug = json.text("slug"), let openedAt = json.time("opened_at")
    else { return nil }
    self.init(username: username, slug: slug, clickId: json.text("click_id"), openedAt: openedAt)
  }
}

extension AdtoAppleSearchAds {
  init(_ json: JsonObject) {
    func id(_ key: String) -> Int? { json.count(key) ?? json.text(key).flatMap { Int($0) } }
    self.init(
      status: json.text("status") ?? "pending", attribution: json.flag("attribution"),
      resolvedAt: json.time("resolved_at"), orgId: id("org_id"), campaignId: id("campaign_id"),
      adGroupId: id("ad_group_id"), keywordId: id("keyword_id"), adId: id("ad_id"),
      conversionType: json.filled("conversion_type"), claimType: json.filled("claim_type"),
      clickDate: json.filled("click_date"), impressionDate: json.filled("impression_date"),
      countryOrRegion: json.filled("country_or_region"), supplyPlacement: json.filled("supply_placement"))
  }
}

extension AdtoAdNetwork {
  init(_ json: JsonObject) {
    self.init(
      status: json.text("status") ?? "pending", touch: json["touch"]?.object.map { AdtoAdNetworkTouch($0) })
  }
}

extension AdtoAdNetworkTouch {
  init(_ json: JsonObject) {
    // Texts, because some networks have ids that are too long for a number. A
    // number is read as its text.
    func id(_ key: String) -> String? { json.filled(key) ?? json.count(key).map { String($0) } }
    self.init(
      network: json.text("network") ?? "", kind: json.text("kind") ?? "", touchedAt: json.time("touched_at"),
      campaignId: id("campaign_id"), campaignName: json.filled("campaign_name"), adGroupId: id("ad_group_id"),
      adGroupName: json.filled("ad_group_name"), adId: id("ad_id"), adName: json.filled("ad_name"),
      publisher: json.filled("publisher"), placement: json.filled("placement"), claimId: id("claim_id"))
  }
}
