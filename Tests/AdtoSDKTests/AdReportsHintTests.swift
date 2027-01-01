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
  private static let lines = """
    <key>NSAdvertisingAttributionReportEndpoint</key>
    <string>https://adto.app</string>
    <key>AttributionCopyEndpoint</key>
    <string>https://adto.app</string>
    """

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
    let cases: [([String: String], String)] = [
      ([one: "https://adto.app", two: "https://adto.app"], "adto"),
      ([one: "https://adto.app"], "adto"), ([two: "https://adto.app"], "adto"),
      ([one: "https://adto.app/"], "adto"), ([two: "HTTPS://AdTo.App"], "adto"),
      ([one: "https://tool.example.com", two: "https://adto.app"], "adto"),
      ([one: "https://adto.app", two: "https://tool.example.com"], "adto"),
      (Self.foreign, "other"), ([two: "https://tool.example.com"], "other"),
      ([one: "https://adto.app.example.com"], "other"), ([one: "https://www.adto.app"], "other"),
      ([one: "https://adto.app/reports"], "other"), ([one: "https://adto.app//"], "other"),
      ([one: "http://adto.app"], "other"), ([one: "adto.app"], "other"), ([one: " https://adto.app"], "other"),
      ([:], "none"), ([one: "", two: " \n"], "none"), (["AnotherKey": "https://adto.app"], "none"),
    ]
    for (infoTexts, word) in cases {
      let h = harness([:], infoTexts)
      await h.open()
      XCTAssertEqual(said(h), [word], "\(infoTexts)")
    }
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

  func testWithoutAReasonThereIsNoHint() async throws {
    let cases: [(String, JsonObject, [String: String], Set<AdtoCollection>?)] = [
      ("one key has it", Self.wanted, Self.foreign.merging([Self.adAttributionKit: "https://adto.app"]) { $1 }, nil),
      ("an older server", [:], [:], nil),
      ("the setup has not begun", ["apple_ad_reports_endpoint": .null], [:], nil),
      ("no address", ["apple_ad_reports_endpoint": .string(" ")], [:], nil),
      (
        "off in the dashboard",
        ["apple_ad_reports": .bool(false), "apple_ad_reports_endpoint": .string("https://adto.app")], [:], nil
      ),
      ("off in the app", Self.wanted, [:], [.pasteboard]),
    ]
    for (name, fields, infoTexts, collect) in cases {
      let h = harness(fields, infoTexts)
      await h.open(Self.config(collect: collect))
      XCTAssertEqual(h.server.installs.count, 1, name)
      XCTAssertEqual(hints(h), [], name)
      let warnings = try await warnings(h)
      XCTAssertEqual(warnings, [], name)
    }
  }

  func testAnAppThatNamesTheReportsGetsTheHint() async {
    let h = harness()
    await h.open(Self.config(collect: [.appleAdReports]))
    XCTAssertEqual(hints(h).count, 1)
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
