import Foundation
import XCTest

@testable import AdtoSDK

final class LinkRulesTests: XCTestCase {
  // MARK: - Which link

  /// The cases that every AdTo SDK shares.
  func testTheSharedLinkCases() throws {
    let file = try XCTUnwrap(Json(Repository.data("Tests/Fixtures/url-cases.json"))?.object)
    let cases = try XCTUnwrap(file["cases"]?.array).compactMap(\.object)
    XCTAssertGreaterThan(cases.count, 30)
    for json in cases {
      let name = try XCTUnwrap(json["name"]?.string)
      let parser = UrlParser(
        baseUrl: try XCTUnwrap(json["baseUrl"]?.string, name), rootDomain: json["linkRootDomain"]?.string,
        ownDomains: json["linkDomains"]?.array?.compactMap(\.string) ?? [], username: json["username"]?.string)
      let expected = json["expect"]?.object.flatMap { expected in
        expected["username"]?.string.flatMap { username in
          expected["slug"]?.string.map { LinkName(username: username, slug: $0) }
        }
      }
      if json["expect"]?.object != nil { XCTAssertNotNil(expected, name) }
      let found = try UrlParts(XCTUnwrap(json["url"]?.string, name)).flatMap(parser.name)
      XCTAssertEqual(found, expected, name)
    }
  }

  func testMoreLinks() {
    let parser = UrlParser(
      baseUrl: "https://api.adto.app", rootDomain: "AdTo.app",
      ownDomains: [" Go.Acme.app. ", "api.adto.app", "x.adto.app"],
      username: "acme")
    let cases: [String: LinkName?] = [
      "https://BOB.adto.app/launch": LinkName(username: "bob", slug: "launch"),
      "https://go.acme.app/spring?x=1": LinkName(username: "acme", slug: "spring"),
      "https://go.acme.app/r/bob/launch": LinkName(username: "bob", slug: "launch"),
      "https://x.adto.app/launch": LinkName(username: "x", slug: "launch"),
      "https://api.adto.app/launch": nil,
      "https://adto.app/launch": nil,
      "https://a.b.adto.app/launch": nil,
      // Without a slug there is nothing to report.
      "https://bob.adto.app": nil,
      "https://bob.adto.app/": nil,
      "https://bob.adto.app//launch": nil,
      "https://go.acme.app/": nil,
      "myapp://products/42?adto_l=bob%2Flaunch": LinkName(username: "bob", slug: "launch"),
      "myapp://products/42?adto_l=bob/launch/x": nil,
      "myapp://products/42?adto_l=-bob/launch": nil,
      "myapp://products/42?adto_l=bob/l%C3%A4unch": nil,
      "myapp://products/42": nil,
      "adto://bob/launch": LinkName(username: "bob", slug: "launch"),
    ]
    for (url, expected) in cases {
      XCTAssertEqual(UrlParts(url).flatMap(parser.name), expected, url)
    }
  }

  /// The app's list and the server's, together.
  func testTheAccountsOwnDomains() async {
    let h = Harness()
    h.server.reply(to: "/api/v1/sdk-config", .wire("sdk-config"))
    var config = Harness.config
    config.linkDomains = ["links.acme.example"]
    await h.start(config)
    func name(_ url: String) async -> LinkName? { await h.core { $0.urlParser.name(UrlParts(url)!) } }
    var early = await name("https://links.acme.example/spring")
    XCTAssertEqual(early, LinkName(username: "", slug: "spring"), "the account is not known yet")
    early = await name("https://go.acme.app/spring")
    XCTAssertNil(early)
    await h.sceneActive()
    for host in ["links.acme.example", "go.acme.app"] {
      let link = await name("https://\(host)/spring")
      XCTAssertEqual(link, LinkName(username: "acme", slug: "spring"))
    }
  }

  // MARK: - Sign-in addresses

  func testSignInAddressesAreSensitive() {
    for url in [
      "fb123456://authorize/?code=abc",
      "li12345://callback",
      "pdk99://pinterest",
      "twitterkit-abc://authorize",
      "com.googleusercontent.apps.123-xyz:/oauth2redirect?code=4/abc",
      "myOAuthscheme://done",
      "custom://x?access_token=AAA",
      "https://demo.adto.app/promo?ID_Token=eyJ",
      "https://demo.adto.app/promo#access_token=AAA&state=1",
      "https://demo.adto.app/promo#state=1&id_token=AAA",
    ] {
      XCTAssertEqual(UrlParts(url).map(LinkFilter.isSensitive), true, url)
    }
  }

  func testOtherAddressesAreNot() {
    for url in [
      "https://demo.adto.app/welcome?adto_click=abc&adto_deeplink=voucher%3Fcode%3DX",
      "myapp://demo/welcome/products/42?color=black",
      "http://localhost:8787/r/demo/e2e",
      "https://demo.adto.app/promo?token_hint=1",
      "fb://profile", "fb12a://x", "li://x", "com.googleusercontent.apps.x-1://y",
      "https://demo.adto.app/promo#my_access_token=1",
      "https://oauth.adto.app/promo",
    ] {
      XCTAssertEqual(UrlParts(url).map(LinkFilter.isSensitive), false, url)
    }
  }

  // MARK: - Doubles

  func testTheSameAddressWithinTenSecondsIsOneTap() {
    var deduper = LinkDeduper()
    let url = "https://demo.adto.app/welcome?adto_click=1"
    XCTAssertTrue(deduper.isNew(url, nowMs: 1_000))
    XCTAssertTrue(deduper.isNew(url + "2", nowMs: 1_000))
    XCTAssertFalse(deduper.isNew(url, nowMs: 3_000))
    XCTAssertFalse(deduper.isNew(url, nowMs: 11_000))
    XCTAssertTrue(deduper.isNew(url, nowMs: 11_001), "the repeats did not make the window longer")
  }
}
