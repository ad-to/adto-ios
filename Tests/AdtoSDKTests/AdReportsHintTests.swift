import XCTest

@testable import AdtoSDK

/// The two lines in the Info.plist that send Apple's copies of ad reports to AdTo: what the install
/// says about them, and the hint for the developer when they are missing.
final class AdReportsHintTests: XCTestCase {
  private static let settings = "/api/v1/sdk-config"
  private static let skAdNetwork = "NSAdvertisingAttributionReportEndpoint"
  private static let adAttributionKit = "AttributionCopyEndpoint"
  private static let foreign = [skAdNetwork: "https://tool.example.com"]
  private static let wanted: JsonObject = [
    "apple_ad_reports": .bool(true), "apple_ad_reports_endpoint": .string("https://adto.app"),
  ]
  private static func line(_ key: String) -> String { "<key>\(key)</key>\n<string>https://adto.app</string>" }
  private static let lines = "\(line(skAdNetwork))\n\(line(adAttributionKit))"

  private static func config(debug: Bool = true, collect: Set<AdtoCollection>? = nil) -> AdtoConfig {
    var config = Harness.config
    config.debugLogging = debug
    config.collect = collect
    return config
  }

  /// The server answers these settings, and the Info.plist has these texts.
  private func harness(_ fields: JsonObject = wanted, _ infoTexts: [String: String] = [:]) -> Harness {
    let h = Harness()
    h.device.values.infoTexts = infoTexts
    answer(h, fields)
    return h
  }

  private func answer(_ h: Harness, _ fields: JsonObject) {
    var json: JsonObject = ["app_id": .string("a")]
    for (key, value) in fields.pairs { json[key] = value }
    h.server.reply(to: Self.settings, .json(Json.object(json).text))
  }

  private func hints(_ h: Harness) -> [String] { h.log.debugLines.filter { $0.contains("Apple's ad reports") } }

  private func warnings(_ h: Harness) async throws -> [String] {
    let call = h.call { await $0.diagnostics() }
    await h.settle()
    return try await call.value().warnings
  }

  private func said(_ h: Harness) -> [String?] {
    h.server.installs.map { $0["apple_ad_reports_endpoint"]?.string }
  }

  // MARK: - The install

  func testTheInstallSaysWhereTheReportsGo() async {
    let one = Self.skAdNetwork
    let two = Self.adAttributionKit
    let adto = "https://adto.app"
    let tool = "https://tool.example.com"
    let cases: [([String: String], String)] = [
      ([one: adto, two: adto], "adto"),
      ([one: adto], "partial"), ([two: adto], "partial"),
      ([one: adto, two: " "], "partial"), ([one: "", two: adto], "partial"),
      ([one: adto, two: tool], "partial"), ([one: tool, two: adto], "partial"),
      ([one: tool, two: tool], "other"), ([one: tool], "other"), ([two: tool], "other"),
      ([one: " ", two: tool], "other"),
      ([:], "none"), ([one: "", two: " \n"], "none"), (["AnotherKey": adto], "none"),
    ]
    for (infoTexts, word) in cases {
      let h = harness([:], infoTexts)
      await h.open()
      XCTAssertEqual(said(h), [word], "\(infoTexts)")
    }
  }

  /// Apple uses only the domain, so what else is in the address changes nothing.
  func testEveryAddressOnTheDomainOfAdToIsAdTos() {
    for address in [
      "https://adto.app", "https://adto.app/", "https://adto.app//", "HTTPS://AdTo.App/",
      "https://adto.app/reports?a=b#c", "https://adto.app?a=b", "https://adto.app:443", "https://adto.app:8443/reports",
      "https://www.adto.app", "https://a-1.b.ADTO.app/x", " https://adto.app", "https://adto.app \n",
      "\t https://acme.adto.app/ ",
    ] {
      XCTAssertEqual(endpoint(address), .adto, address)
    }
    for address in [
      "https://tool.example.com", "http://adto.app", "adto.app", "//adto.app", "https:adto.app", "https://",
      "https://adto.app.example.com", "https://adto.app.", "https://myadto.app", "https://notadto.app/adto.app",
      "https://adtoXapp", "https://example.com/https://adto.app", "https://example.com?https://adto.app",
      "https://example.com/.adto.app", "https://example.com#.adto.app", "https://adto.app@example.com",
      "https://adto.app:443@example.com", "https://.adto.app", "x https://adto.app", "https://adto.app x",
      "https:// adto.app", "https://user@adto.app", "https://adto.app:44a",
    ] {
      XCTAssertEqual(endpoint(address), .other, address)
    }
  }

  /// This address under both keys.
  private func endpoint(_ address: String) -> AdReportsEndpoint {
    let device = FakeDevice()
    device.values.infoTexts = [Self.skAdNetwork: address, Self.adAttributionKit: address]
    return .inApp(device)
  }

  /// Such as a number or a list. It is there, so the key is not missing.
  func testAValueThatIsNoTextIsAnotherAddress() async throws {
    let h = harness()
    h.device.values.infoSwitches = [Self.skAdNetwork: true]
    await h.open(Self.config())
    XCTAssertEqual(said(h), ["other"])
    XCTAssertTrue(try XCTUnwrap(hints(h).first).contains("go to another tool"))
    h.device.values.infoTexts = [Self.adAttributionKit: "https://adto.app"]
    let warnings = try await warnings(h)
    XCTAssertTrue(try XCTUnwrap(warnings.first).contains("another tool gets these reports"))
  }

  func testNoRequestAndNoLogNamesTheOtherAddress() async throws {
    let h = harness(Self.wanted, Self.foreign)
    await h.open(Self.config())
    XCTAssertEqual(said(h), ["other"])
    let warnings = try await warnings(h)
    XCTAssertEqual(warnings.count, 1)
    for text in h.log.debugLines + h.log.warnings + warnings + h.server.installs.map({ Json.object($0).text }) {
      XCTAssertFalse(text.contains("tool.example.com"), text)
    }
  }

  // MARK: - The hint

  func testTheHintHasTheLinesAndWhereTheyGo() async throws {
    let h = harness()
    await h.open(Self.config())
    let hint = try XCTUnwrap(hints(h).first)
    XCTAssertEqual(hints(h).count, 1)
    XCTAssertTrue(hint.contains("\n\(Self.lines)\n"), hint)
    XCTAssertTrue(hint.contains("your target's Info.plist"), hint)
    XCTAssertTrue(hint.contains("dashboard"), hint)
    XCTAssertFalse(hint.contains("another tool"), hint)
    let warnings = try await warnings(h)
    XCTAssertEqual(warnings, [hint])
  }

  func testTheHintSaysWhatReplacingAnotherAddressDoes() async throws {
    let h = harness(Self.wanted, Self.foreign)
    await h.open(Self.config())
    let hint = try XCTUnwrap(hints(h).first)
    XCTAssertEqual(hints(h).count, 1)
    XCTAssertTrue(hint.contains("go to another tool"), hint)
    XCTAssertTrue(hint.contains("stops that tool's reports"), hint)
    XCTAssertTrue(hint.contains("\n\(Self.lines)\n"), hint)
    XCTAssertTrue(hint.contains("dashboard"), hint)
  }

  func testWithOneLineTheHintHasOnlyTheOther() async throws {
    let (one, two) = (Self.skAdNetwork, Self.adAttributionKit)
    for (infoTexts, missing, there) in [
      ([two: "https://adto.app"], one, two), ([one: "https://adto.app", two: " "], two, one),
    ] {
      let h = harness(Self.wanted, infoTexts)
      await h.open(Self.config())
      let hint = try XCTUnwrap(hints(h).first)
      XCTAssertEqual(hints(h).count, 1)
      XCTAssertTrue(hint.contains("only in part"), hint)
      XCTAssertTrue(hint.contains("\n\(Self.line(missing))\n"), hint)
      XCTAssertFalse(hint.contains(there), hint)
      XCTAssertTrue(hint.contains("your target's Info.plist"), hint)
      XCTAssertTrue(hint.contains("dashboard"), hint)
      XCTAssertFalse(hint.contains("tool"), hint)
      let warnings = try await warnings(h)
      XCTAssertEqual(warnings, [hint])
    }
  }

  func testTheHintSaysWhoGetsTheOtherPart() async throws {
    let h = harness(Self.wanted, Self.foreign.merging([Self.adAttributionKit: "https://adto.app"]) { $1 })
    await h.open(Self.config())
    let hint = try XCTUnwrap(hints(h).first)
    XCTAssertEqual(hints(h).count, 1)
    XCTAssertTrue(hint.contains("only in part"), hint)
    XCTAssertTrue(hint.contains("another tool gets these reports"), hint)
    XCTAssertTrue(hint.contains("stops that tool's reports"), hint)
    XCTAssertTrue(hint.contains("\n\(Self.line(Self.skAdNetwork))\n"), hint)
    XCTAssertFalse(hint.contains(Self.adAttributionKit), hint)
    XCTAssertTrue(hint.contains("dashboard"), hint)
    XCTAssertFalse(hint.contains("tool.example.com"), hint)
  }

  func testWithoutAReasonThereIsNoHint() async throws {
    let cases: [(String, JsonObject, [String: String])] = [
      (
        "both keys have it", Self.wanted,
        [Self.skAdNetwork: "https://adto.app", Self.adAttributionKit: "https://www.adto.app/"]
      ),
      ("an older server", [:], [:]),
      ("the setup has not begun", ["apple_ad_reports_endpoint": .null], [:]),
      ("no address", ["apple_ad_reports_endpoint": .string(" ")], [:]),
      (
        "off in the dashboard",
        ["apple_ad_reports": .bool(false), "apple_ad_reports_endpoint": .string("https://adto.app")], [:]
      ),
    ]
    for (name, fields, infoTexts) in cases {
      let h = harness(fields, infoTexts)
      await h.open(Self.config())
      XCTAssertEqual(h.server.installs.count, 1, name)
      XCTAssertEqual(hints(h), [], name)
      let warnings = try await warnings(h)
      XCTAssertEqual(warnings, [], name)
    }
  }

  /// Also without them on its list: the lines are missing all the same.
  func testAnAppThatNamesTheReportsGetsTheHint() async throws {
    for collect: Set<AdtoCollection> in [[.appleAdReports], [.pasteboard]] {
      let h = harness()
      await h.open(Self.config(collect: collect))
      XCTAssertEqual(hints(h).count, 1, "\(collect)")
      let warnings = try await warnings(h)
      XCTAssertEqual(warnings, hints(h), "\(collect)")
    }
  }

  /// A release app prints nothing. Only who asks gets the answer.
  func testItIsPrintedOnlyWithDebugLogging() async throws {
    let h = harness()
    await h.open(Self.config(debug: false))
    let warnings = try await warnings(h)
    XCTAssertEqual(warnings.count, 1)
    XCTAssertEqual(h.log.debugLines, [])
    XCTAssertEqual(h.log.warnings, [])
  }

  func testItIsPrintedOnceInALaunch() async throws {
    let h = harness([
      "apple_ad_reports_endpoint": .string("https://adto.app"), "cache_seconds": .int(0),
    ])
    await h.open(Self.config())
    _ = try await warnings(h)
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertGreaterThan(h.server.requests(to: Self.settings).count, 1)
    XCTAssertEqual(hints(h).count, 1)
    await h.relaunch()
    await h.open(Self.config())
    XCTAssertEqual(hints(h).count, 2)
  }

  func testSavedSettingsThatAreFreshAreEnough() async {
    let h = harness()
    await h.open(Self.config(debug: false))
    await h.relaunch()
    await h.open(Self.config())
    XCTAssertEqual(h.server.requests(to: Self.settings).count, 0)
    XCTAssertEqual(hints(h).count, 1)
  }

  /// The setup can have changed in the dashboard since then.
  func testOldSettingsSayNothing() async {
    let h = harness()
    await h.open(Self.config(debug: false))
    await h.advance(2 * 3_600_000)
    await h.relaunch()
    answer(h, ["apple_ad_reports_endpoint": .null])
    await h.open(Self.config())
    XCTAssertEqual(h.server.requests(to: Self.settings).count, 1)
    XCTAssertEqual(hints(h), [])
  }

  func testAnAnswerAfterANoSaysNothing() async throws {
    let h = harness()
    h.server.reply(
      to: Self.settings,
      .json(#"{"app_id":"a","apple_ad_reports_endpoint":"https://adto.app"}"#, delayMs: 5_000))
    await h.open(Self.config())
    try await h.adto.setEnabled(false)
    await h.advance(10_000)
    XCTAssertEqual(hints(h), [])
  }
}
