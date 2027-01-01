import Foundation
import XCTest

@testable import AdtoSDK

/// The server's own sample answers. The server's tests hold every answer to
/// their shape.
final class WireTests: XCTestCase {
  private func fixture(_ name: String) throws -> JsonObject {
    try XCTUnwrap(Json(Repository.data("Tests/Fixtures/wire/\(name).json"))?.object, name)
  }

  func testEveryFixtureIsReadByATestBelow() throws {
    let files = try FileManager.default.contentsOfDirectory(
      atPath: Repository.root.appendingPathComponent("Tests/Fixtures/wire").path)
    XCTAssertEqual(
      Set(files.map { $0.replacingOccurrences(of: ".json", with: "") }),
      [
        "install-verdict-matched", "install-verdict-organic", "attribution", "attribution-network", "link", "link-page",
        "temp-link", "resolution", "error", "sdk-config",
      ], "a new sample answer needs a test here")
  }

  // MARK: - Installs

  func testAMatchedInstall() throws {
    let install = AdtoInstall(try fixture("install-verdict-matched"))
    XCTAssertTrue(install.matched)
    XCTAssertEqual(install.type, "non-organic")
    XCTAssertEqual(install.matchSource, "referrer")
    XCTAssertEqual(install.referrerSource, "google_play")
    XCTAssertEqual(install.matchConfidence, "guaranteed")
    XCTAssertEqual(install.username, "acme")
    XCTAssertEqual(install.slug, "promo")
    XCTAssertEqual(install.installId, "00000001-0000-4000-8000-000000000000")
    XCTAssertEqual(install.clickedAt, IsoTime.date("2026-10-12T09:00:00Z"))
    XCTAssertEqual(install.link?.slug, "promo")
    XCTAssertEqual(install.link?.target, "https://example.com/dest")
    XCTAssertNil(install.link?.referrerCustomerId)
    XCTAssertEqual(install.routing?.slug, "promo")
    XCTAssertEqual(install.routing?.confidence, "guaranteed")
    XCTAssertFalse(install.isReinstall)
    XCTAssertEqual(install.countedAs, "install")
    XCTAssertNil(install.network)
  }

  func testAnInstallThroughAReferralLinkNamesTheReferrer() throws {
    var json = try fixture("install-verdict-matched")
    var link = try XCTUnwrap(json["link"]?.object)
    link["referrer_customer_id"] = .string("alice")
    json["link"] = .object(link)
    XCTAssertEqual(AdtoInstall(json).link?.referrerCustomerId, "alice")
  }

  func testAnOrganicInstall() throws {
    let install = AdtoInstall(try fixture("install-verdict-organic"))
    XCTAssertFalse(install.matched)
    XCTAssertEqual(install.type, "organic")
    XCTAssertNil(install.matchSource)
    XCTAssertNil(install.routing)
    XCTAssertNil(install.slug)
    XCTAssertNotNil(install.installId)
  }

  func testAnAttribution() throws {
    let install = AdtoInstall(try fixture("attribution"))
    XCTAssertTrue(install.matched)
    XCTAssertNil(install.lastOpen)
  }

  func testAnInstallThatAppleAdsHas() throws {
    let install = AdtoInstall(try fixture("attribution-network"))
    XCTAssertFalse(install.matched)
    XCTAssertEqual(install.appleSearchAds?.attribution, true)
    XCTAssertEqual(install.appleSearchAds?.campaignId, 542_370_539)
    XCTAssertEqual(install.appleSearchAds?.clickDate, "2026-10-08T17:17Z")
    XCTAssertEqual(install.network?.status, "resolved")
    XCTAssertEqual(
      install.network?.touch,
      AdtoAdNetworkTouch(
        network: "apple_ads", kind: "click", touchedAt: IsoTime.date("2026-10-08T17:17:00Z"), campaignId: "542370539",
        adGroupId: "542317095", adId: "542317136"))
  }

  func testClickParametersOfAnInstall() throws {
    let install = AdtoInstall(
      try XCTUnwrap(
        Json(
          #"""
          {"matched":true,"slug":"shop","deep_link":"voucher?code=ABC",
           "click_params":{"deep_link":"voucher?code=ABC","label":"2323","campaign":null,
                           "query":{"product":"camera","n":3}},
           "routing":{"click_params":{"query":{}}}}
          """#)?.object))
    XCTAssertEqual(install.type, "non-organic")
    XCTAssertEqual(install.deepLink, "voucher?code=ABC")
    // A value that is no text is not one the server sends.
    XCTAssertEqual(
      install.clickParams, AdtoClickParams(deepLink: "voucher?code=ABC", label: "2323", query: ["product": "camera"]))
    XCTAssertEqual(install.routing?.clickParams, AdtoClickParams())
  }

  func testWrongValuesLeaveTheOthers() throws {
    let install = AdtoInstall(
      try XCTUnwrap(
        Json(
          #"""
          {"matched":"yes","type":7,"link":{"slug":"no url"},"last_open":[],"fraud_flags":["a",1],"install_id":"i",
           "clicked_at":"soon","apple_search_ads":{"campaign_id":"12","status":null},
           "network":{"touch":{"campaign_id":123456789012345678,"campaign_name":""}}}
          """#)?.object))
    XCTAssertEqual(
      install,
      AdtoInstall(
        matched: false, type: "organic", fraudFlags: ["a"], installId: "i",
        appleSearchAds: AdtoAppleSearchAds(status: "pending", campaignId: 12),
        network: AdtoAdNetwork(
          status: "pending", touch: AdtoAdNetworkTouch(network: "", kind: "", campaignId: "123456789012345678"))))
  }

  // MARK: - Links

  func testALink() throws {
    let link = try XCTUnwrap(AdtoLink(fixture("link")))
    XCTAssertEqual(link.slug, "spring")
    XCTAssertEqual(link.target, "https://example.com/s")
    XCTAssertEqual(link.url, "https://acme.adto.app/spring")
    XCTAssertEqual(link.campaign, "c1")
    XCTAssertEqual(link.metadata, ["screen": "sale"])
    XCTAssertEqual(link.createdVia, "api")
    XCTAssertNil(link.iosTapToStore)
    XCTAssertNil(link.expiresAt)
  }

  func testAPageOfLinks() throws {
    let page = try fixture("link-page")
    XCTAssertEqual(page["data"]?.array?.compactMap { $0.object.flatMap { AdtoLink($0) } }.map(\.slug), ["spring"])
  }

  func testATemporaryLink() throws {
    let json = try fixture("temp-link")
    XCTAssertEqual(AdtoLink(json)?.slug.hasPrefix("t_"), true)
    XCTAssertEqual(AdtoLink(json)?.expiresAt, IsoTime.date("2026-10-12T09:00:00Z"))
    XCTAssertEqual(AdtoLinkResolution(json)?.ttlSeconds, 600)
  }

  func testWhereALinkLeads() throws {
    let json = try fixture("resolution")
    let resolution = try XCTUnwrap(AdtoLinkResolution(json))
    XCTAssertEqual(resolution.slug, "spring")
    XCTAssertEqual(resolution.type, "permanent")
    XCTAssertNil(resolution.expiresAt)
    XCTAssertNil(resolution.deepLinkPath)
    var paths = json
    paths["android_deep_link_path"] = .string("products/1")
    XCTAssertEqual(AdtoLinkResolution(paths)?.deepLinkPath, "products/1")
    paths["ios_deep_link_path"] = .string("feed")
    XCTAssertEqual(AdtoLinkResolution(paths)?.deepLinkPath, "feed")
    for key in ["slug", "url", "created_at"] {
      var broken = json
      broken[key] = nil
      XCTAssertNil(AdtoLinkResolution(broken), key)
    }
  }

  // MARK: - Settings and errors

  func testTheSettings() throws {
    var json = try fixture("sdk-config")
    json["$source"] = nil
    let settings = SdkSettings(json)
    XCTAssertEqual(settings.linkHosts, ["go.acme.app", "acme.adto.app"])
    XCTAssertEqual(settings.username, "acme")
    XCTAssertEqual(settings.environment, .live)
    XCTAssertEqual(settings.readClipboardOnInstall, true)
    var written = Json(Json.object(settings.json).text)?.object
    // A sample from before this switch and its address: on then, and no address.
    XCTAssertEqual(written?["apple_ad_reports"], json["apple_ad_reports"] ?? .bool(true))
    XCTAssertEqual(written?["apple_ad_reports_endpoint"], json["apple_ad_reports_endpoint"] ?? .null)
    written?["apple_ad_reports"] = json["apple_ad_reports"]
    written?["apple_ad_reports_endpoint"] = json["apple_ad_reports_endpoint"]
    XCTAssertEqual(written, json, "nothing is lost")
  }

  func testAnError() throws {
    let body = Json.object(try fixture("error")).data
    let error = AdtoError.refused(
      HttpResponse(status: 404, headers: ["x-request-id": "header"], body: body), failure: "Failed", nowMs: 0)
    XCTAssertEqual(error.type, .api)
    XCTAssertEqual(error.statusCode, 404)
    XCTAssertEqual(error.code, "not_found")
    XCTAssertEqual(error.message, "Link not found")
    XCTAssertEqual(error.requestId, "00000006-0000-4000-8000-000000000000")
  }

  func testErrorsOfOtherShapes() {
    func error(_ status: Int, _ body: String, _ headers: [String: String] = [:]) -> AdtoError {
      .refused(
        HttpResponse(status: status, headers: headers, body: Data(body.utf8)), failure: "Failed to create link",
        nowMs: 1_798_200_000_000)
    }
    let taken = error(
      409, #"{"error":{"code":"conflict","message":"Slug already exists","slug":"spring","request_id":"r1"}}"#,
      ["retry-after": "1"])
    XCTAssertEqual(taken.details["slug"], "spring")
    XCTAssertEqual(taken.details["retry_after_ms"], 1000)
    let page = error(502, "<html>Bad gateway</html>", ["x-request-id": "from-header"])
    XCTAssertEqual(page.message, "Failed to create link (HTTP 502)")
    XCTAssertEqual(page.requestId, "from-header")
    XCTAssertNil(page.code)
    XCTAssertEqual(page.details, [:])
    XCTAssertEqual(error(400, #"{"error":"old shape"}"#).message, "Failed to create link (HTTP 400)")
    let busy = error(429, "", ["retry-after": "Fri, 25 Dec 2026 12:00:30 GMT"])
    XCTAssertEqual(busy.details, ["retry_after_ms": 30_000])
  }

  // MARK: - Every field

  /// Changes each field of a sample answer and looks whether the type notices.
  func testNoFieldIsForgotten() throws {
    try check("install-verdict-matched") { AdtoInstall($0) }
    try check("attribution") { AdtoInstall($0) }
    try check("attribution-network") { AdtoInstall($0) }
    try check("resolution") { AdtoLinkResolution($0) }
    try check("sdk-config") { SdkSettings($0) }
    // Not in version 1 of this SDK, or only for older ones.
    try check("link", ignoring: ["name", "group_ids", "redirect_url", "desktop_qr", "routing_rules"]) { AdtoLink($0) }
    let install = try fixture("attribution-network")
    try check(XCTUnwrap(install["apple_search_ads"]?.object), "Apple Ads") { AdtoAppleSearchAds($0) }
    try check(XCTUnwrap(install["network"]?.object?["touch"]?.object), "touch") { AdtoAdNetworkTouch($0) }
    let matched = try fixture("attribution")
    try check(XCTUnwrap(matched["routing"]?.object), "routing") { AdtoDeferredRoute($0) }
    try check(XCTUnwrap(matched["link"]?.object), "link of an install") { AdtoInstallLink($0) }
  }

  private func check<Model: Equatable>(
    _ name: String, ignoring ignored: Set<String> = [], _ read: (JsonObject) -> Model
  ) throws {
    try check(fixture(name), name, ignoring: ignored, read)
  }

  private func check<Model: Equatable>(
    _ json: JsonObject, _ name: String, ignoring ignored: Set<String> = [], _ read: (JsonObject) -> Model
  ) {
    let probes: [Json] = [
      .string("other"), .string("test"), .string("2020-01-01T00:00:00.000Z"), .bool(true), .bool(false), .int(77),
      .array([.string("other")]), .array([.object(["name": .string("other")])]),
      .object([
        "slug": .string("other"), "username": .string("other"), "url": .string("other"), "status": .string("other"),
        "created_at": .string("2020-01-01"), "opened_at": .string("2020-01-01"),
      ]),
    ]
    for (key, _) in json.pairs where key != "$source" && !ignored.contains(key) {
      let isNoticed = probes.contains { probe in
        var changed = json
        changed[key] = probe
        return read(changed) != read(json)
      }
      XCTAssertTrue(isNoticed, "\(name): \(key) is not read")
    }
  }
}
