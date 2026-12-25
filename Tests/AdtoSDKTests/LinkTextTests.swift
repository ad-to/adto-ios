import Foundation
import XCTest

@testable import AdtoSDK

final class LinkTextTests: XCTestCase {
  // MARK: - The parts of a link

  func testParts() {
    let parts = UrlParts("HTTPS://User:Pw@Bob.AdTo.app:8443/launch/gift%20card/?a=1&b=2%203&a=x+y#end?no")
    XCTAssertEqual(parts?.scheme, "https")
    XCTAssertEqual(parts?.host, "bob.adto.app")
    XCTAssertEqual(parts?.pathSegments, ["launch", "gift card", ""])
    XCTAssertEqual(parts?.rawQuery, "a=1&b=2%203&a=x+y")
    XCTAssertEqual(parts?.fragment, "end?no")
    XCTAssertEqual(parts?.query("a"), "x y")
    XCTAssertEqual(parts?.query("b"), "2 3")
    XCTAssertNil(parts?.query("c"))
  }

  func testUnusualLinks() {
    XCTAssertEqual(UrlParts("myapp://open")?.host, "open")
    XCTAssertEqual(UrlParts("myapp://open")?.pathSegments, [])
    XCTAssertEqual(UrlParts("myapp:open/me")?.pathSegments, ["open", "me"])
    XCTAssertEqual(UrlParts("http://[2001:DB8::1]:80/x")?.host, "2001:db8::1")
    XCTAssertEqual(UrlParts("https://a.b/%zz/%C3%A9/%FF")?.pathSegments, ["%zz", "é", "%FF"])
    XCTAssertEqual(UrlParts("https://a.b?x=1")?.host, "a.b")
    for text in ["", "/path", "bob.adto.app/x", "1a://b", ":x", "ä://b"] { XCTAssertNil(UrlParts(text), text) }
  }

  func testTextForALink() {
    XCTAssertEqual(UrlText.component("a b/c?é'(1)*"), "a%20b%2Fc%3F%C3%A9'(1)*")
    XCTAssertEqual(UrlText.queryComponent("a b/c&d=é+1"), "a+b%2Fc%26d%3D%C3%A9%2B1")
  }

  // MARK: - What the address of a link carried

  private func params(_ query: String) -> AdtoClickParams? {
    AdtoClickParams(url: "https://demo.adto.app/shop?\(query)")
  }

  func testTheAdtoValuesAndTheLinksOwnParameters() {
    let params = params("adto_label=2323&adto_deeplink=myapp%3A%2F%2Fvoucher&label=x&adj_campaign=y&adto_tracker=t1")
    XCTAssertEqual(params?.label, "2323")
    XCTAssertEqual(params?.deepLink, "myapp://voucher")
    XCTAssertEqual(params?.tracker, "t1")
    XCTAssertNil(params?.campaign)
    XCTAssertEqual(params?.query, ["label": "x", "adj_campaign": "y"])
  }

  func testALinkWithoutAnyHasNoClickParams() {
    XCTAssertNil(params("utm_source=x&_ch=1&_ref=y&UTM_Medium=z&adto_label=%20"))
    XCTAssertNil(AdtoClickParams(url: "https://demo.adto.app/promo"))
    XCTAssertNil(AdtoClickParams(url: "no link"))
  }

  func testTheLimitsOfTheServer() {
    let many = (0..<25).map { "k\($0)=v\($0)" }.joined(separator: "&")
    let query = params("\(String(repeating: "x", count: 65))=long&big=\(String(repeating: "v", count: 257))&\(many)")?
      .query
    XCTAssertEqual(query.map { Set($0.keys) }, Set((0..<20).map { "k\($0)" }))
    XCTAssertEqual(params("a=1&a=2&empty=")?.query, ["a": "1", "empty": ""])
    // 2 KB for all of them.
    let long = (0..<10).map { "k\($0)=\(String(repeating: "v", count: 250))" }.joined(separator: "&")
    XCTAssertEqual(params(long)?.query?.count, 7)
  }

  func testARepeatedKeyTakesItsFirstValidValue() {
    let long = String(repeating: "v", count: 257)
    XCTAssertEqual(params("ref=\(long)&ref=good&tab=%01&tab=ok")?.query, ["ref": "good", "tab": "ok"])
    // The limit counts in the order of the link.
    let middle = (0..<19).map { "k\($0)=v" }.joined(separator: "&")
    let query = params("a=\(long)&\(middle)&a=ok&last=1")?.query
    XCTAssertEqual(query?.count, 20)
    XCTAssertEqual(query?["a"], "ok")
    XCTAssertNil(query?["last"])
  }

  func testDecodingIsThatOfTheServer() {
    XCTAssertEqual(
      params("q=a+b%20c&flag&&pct=100%25&raw=%zz")?.query, ["q": "a b c", "flag": "", "pct": "100%", "raw": "%zz"])
  }

  func testALinkClickKnowsWhatItsAddressCarried() {
    let click = AdtoLinkClick(
      originalUrl: "https://demo.adto.app/shop?product=camera&adto_campaign=spring", slug: "shop", username: "demo",
      receivedAt: Date())
    XCTAssertEqual(click.clickParams?.campaign, "spring")
    XCTAssertEqual(click.clickParams?.query, ["product": "camera"])
    XCTAssertFalse(click.isResolved)
  }
}
