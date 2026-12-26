import Foundation
import XCTest

@testable import AdtoSDK

/// What `diagnostics()` says is wrong, and that it sends and changes nothing.
final class DiagnosticsTests: XCTestCase {
  private static let noSettings =
    "The app could not be compared with the dashboard: the SDK has no settings from the server yet. "
    + "It asks for them after the first screen, while collection is on."

  /// An app that is as the server's sample settings say.
  private static let config: AdtoConfig = {
    var config = Harness.config
    config.linkDomains = [" GO.acme.app. "]
    return config
  }()

  private func harness(isReleaseBuild: Bool = false) -> Harness {
    let h = Harness(
      wiring: Wiring { core in
        var slots = Wiring.complete.slots(core)
        slots.insight = Insight(core, isReleaseBuild: isReleaseBuild)
        return slots
      })
    h.device.values.appInfo?.bundleID = "com.example.testapp"
    h.device.values.urlSchemes = ["other", "ACME"]
    return h
  }

  /// The SDK has asked the server for the settings, whose sample has these changes.
  private func opened(
    _ config: AdtoConfig = config, settings: JsonObject = [:], isReleaseBuild: Bool = false
  ) async -> Harness {
    let h = harness(isReleaseBuild: isReleaseBuild)
    var json = Json(FakeServer.Reply.wire("sdk-config").body)?.object ?? [:]
    for (key, value) in settings.pairs { json[key] = value }
    h.server.reply(to: "/api/v1/sdk-config", .json(Json.object(json).text))
    await h.start(config)
    await h.sceneActive()
    return h
  }

  /// Asks, and checks that nothing leaves the phone and nothing on it changes.
  private func diagnostics(_ h: Harness, line: UInt = #line) async throws -> AdtoDiagnostics {
    let requests = h.server.requests.count
    let files = StateFile.allCases.map { h.disk[$0] }
    let call = h.call { await $0.diagnostics() }
    await h.settle()
    let diagnostics = try await call.value()
    await h.settle()
    XCTAssertEqual(h.server.requests.count, requests, "it sends nothing", line: line)
    XCTAssertEqual(StateFile.allCases.map { h.disk[$0] }, files, "it saves nothing", line: line)
    return diagnostics
  }

  func testAnAppThatIsSetUpRightIsOK() async throws {
    let h = await opened()
    let diagnostics = try await diagnostics(h)
    XCTAssertEqual(diagnostics, AdtoDiagnostics(startErrors: [], warnings: []))
    XCTAssertTrue(diagnostics.isOK)
  }

  func testWhatTheDashboardDoesNotHaveIsNotCompared() async throws {
    let settings: [JsonObject] = [
      ["ios_bundle_id": .null, "ios_app_scheme": .null, "link_hosts": .array([])],
      ["ios_bundle_id": .string(""), "ios_app_scheme": .string("")],
    ]
    for settings in settings {
      let h = await opened(settings: settings)
      h.device.values.appInfo?.bundleID = "com.example.other"
      h.device.values.urlSchemes = []
      let warnings = try await diagnostics(h).warnings
      XCTAssertEqual(warnings, [])
    }
  }

  // MARK: - Each warning

  func testAnotherBundleId() async throws {
    let h = await opened()
    h.device.values.appInfo?.bundleID = "com.example.dev"
    let warnings = try await diagnostics(h).warnings
    XCTAssertEqual(warnings, ["The dashboard has bundle ID com.example.testapp, this build is com.example.dev."])
  }

  func testAURLSchemeThatTheAppDoesNotHave() async throws {
    let h = await opened()
    h.device.values.urlSchemes = ["acme2"]
    let warnings = try await diagnostics(h).warnings
    XCTAssertEqual(warnings, ["The URL scheme \"acme\" from the dashboard is not in Info.plist CFBundleURLTypes."])
  }

  /// The domains under AdTo's own need no list.
  func testALinkDomainThatTheAppDoesNotList() async throws {
    var config = Self.config
    config.linkDomains = ["links.acme.app"]
    let warnings = try await diagnostics(await opened(config)).warnings
    XCTAssertEqual(
      warnings,
      [
        "The link domain go.acme.app is not in AdtoConfig.linkDomains: its links can be dropped at the first launch, "
          + "until the SDK has the settings from the server."
      ])
  }

  func testAKeyOfTheOtherEnvironment() async throws {
    let expectsTest = "This build expects a test key, but its key belongs to the live environment."
    let expectsLive = "This build expects a live key, but its key belongs to the test environment."
    let release = "A release build with a test environment key: its installs and events stay out of your live numbers."
    let cases: [(expected: AdtoEnvironment?, key: String, isReleaseBuild: Bool, warning: String?)] = [
      (nil, "live", false, nil), (nil, "live", true, nil), (nil, "test", false, nil), (nil, "test", true, release),
      (.live, "live", true, nil), (.live, "test", false, expectsLive), (.live, "test", true, expectsLive),
      (.test, "test", true, nil), (.test, "live", false, expectsTest), (.test, "live", true, expectsTest),
    ]
    for (expected, key, isReleaseBuild, warning) in cases {
      var config = Self.config
      config.environment = expected
      let h = await opened(config, settings: ["environment": .string(key)], isReleaseBuild: isReleaseBuild)
      let warnings = try await diagnostics(h).warnings
      XCTAssertEqual(warnings, warning.map { [$0] } ?? [], "\(String(describing: expected)) \(key) \(isReleaseBuild)")
    }
  }

  func testTheTestsAreADebugBuild() {
    XCTAssertFalse(Insight.isReleaseBuild)
  }

  // MARK: - When it is asked

  func testWithoutSettingsItSaysThatNothingWasCompared() async throws {
    let background = harness()
    await background.start()
    let beforeAScreen = try await diagnostics(background).warnings
    XCTAssertEqual(beforeAScreen, [Self.noSettings])

    let off = harness()
    await off.open(enabled: false)
    let beforeAYes = try await diagnostics(off).warnings
    XCTAssertEqual(beforeAYes, [Self.noSettings])
    XCTAssertEqual(off.server.lines, [])

    let offline = harness()
    offline.server.reply(to: "/api/v1/sdk-config", .fails(.dns))
    await offline.open()
    let withoutAnAnswer = try await diagnostics(offline).warnings
    XCTAssertEqual(withoutAnAnswer, [Self.noSettings])
  }

  /// The app asks right after its first screen. An app that has no settings yet must
  /// not be told so when they come a moment later.
  func testItWaitsForSettingsThatAreOnTheirWay() async throws {
    let h = harness()
    h.server.reply(to: "/api/v1/sdk-config", .wire("sdk-config", delayMs: 2_000))
    await h.start(Self.config)
    await h.sceneActive()
    let call = h.call { await $0.diagnostics() }
    await h.advance(1_999)
    XCTAssertFalse(call.isDone)
    await h.advance(1)
    XCTAssertTrue(call.isDone)
    let warnings = try await call.value().warnings
    XCTAssertEqual(warnings, [])
    XCTAssertEqual(h.server.requests(to: "/api/v1/sdk-config").count, 1, "it joined the one on its way")
  }

  /// The wait for the phone is a part of that time and adds nothing to it.
  func testItDoesNotWaitLongerThanTheStartDoes() async throws {
    let h = harness()
    h.server.reply(to: "/api/v1/sdk-config", .wire("sdk-config", delayMs: 20_000))
    await h.start(Self.config)
    await h.sceneActive()
    _ = h.device.hold(.appInfo)
    let call = h.call { await $0.diagnostics() }
    await h.advance(ServerSettings.firstWaitMs - 1)
    XCTAssertFalse(call.isDone)
    await h.advance(1)
    XCTAssertTrue(call.isDone)
    let warnings = try await call.value().warnings
    XCTAssertEqual(warnings, [Self.noSettings])
  }

  func testANoEndsTheWaitForTheSettings() async throws {
    let h = harness()
    _ = h.server.holdAnswers(to: "/api/v1/sdk-config")
    await h.start(Self.config)
    await h.sceneActive()
    let call = h.call { await $0.diagnostics() }
    await h.settle()
    XCTAssertFalse(call.isDone)
    try await h.adto.setEnabled(false)
    await h.settle()
    XCTAssertTrue(call.isDone)
    let warnings = try await call.value().warnings
    XCTAssertEqual(warnings, [Self.noSettings])
    // Asked after it, there is nothing to wait for.
    let after = try await diagnostics(h).warnings
    XCTAssertEqual(after, [Self.noSettings])
  }

  /// With the settings of an earlier launch it needs neither consent nor a screen.
  func testAfterANoItStillCompares() async throws {
    let h = await opened()
    h.device.values.appInfo?.bundleID = "com.example.dev"
    try await h.adto.setEnabled(false)
    let afterANo = try await diagnostics(h).warnings
    XCTAssertEqual(afterANo.count, 1)
    await h.relaunch()
    await h.start(Self.config)
    let inTheBackground = try await diagnostics(h).warnings
    XCTAssertEqual(inTheBackground, afterANo)
    XCTAssertEqual(h.server.lines, [])
  }

  func testAChoiceThatCannotBeReadIsSaid() async throws {
    let h = await opened()
    await h.relaunch()
    h.disk[.sdkState] = ""
    await h.start(Self.config)
    let warnings = try await diagnostics(h).warnings
    XCTAssertEqual(warnings, ["Collection is off: the saved choice could not be read."])
    try await h.adto.setEnabled(true)
    let answered = try await diagnostics(h).warnings
    XCTAssertEqual(answered, [])
  }

  func testAStartThatFailedIsAllThatItSays() async throws {
    let h = harness()
    await h.start(AdtoConfig(apiKey: ""))
    let diagnostics = try await diagnostics(h)
    XCTAssertEqual(diagnostics.startErrors, ["AdTo was not initialized: the API key is empty."])
    XCTAssertEqual(diagnostics.warnings, [])
  }

  func testBeforeTheStartItSaysThatTheSDKIsNotStarted() async throws {
    let h = harness()
    let early = try await diagnostics(h)
    XCTAssertEqual(early.startErrors, ["Adto is not initialized. Call initialize() first."])
    XCTAssertEqual(early.warnings, [])
    XCTAssertFalse(early.isOK)
    await h.start(Self.config)
    let started = try await diagnostics(h)
    XCTAssertEqual(started.startErrors, [])
  }

  /// Also when a no comes meanwhile: it is no report, so nothing stops it.
  func testAPhoneThatDoesNotAnswerIsNotWaitedForLong() async throws {
    let h = await opened()
    h.device.values.urlSchemes = []
    let hold = h.device.hold(.appInfo)
    let call = h.call { await $0.diagnostics() }
    await h.settle()
    try await h.adto.setEnabled(false)
    await h.advance(Diagnostics.appInfoWaitMs - 1)
    XCTAssertFalse(call.isDone)
    await h.advance(1)
    XCTAssertTrue(call.isDone)
    let warnings = try await call.value().warnings
    XCTAssertEqual(warnings.count, 1, "the rest is compared all the same")
    hold.release()
  }

  // MARK: - The log

  func testTheDebugLogSaysHowTheSDKIsWithoutNamingAnybody() async throws {
    var config = Self.config
    config.debugLogging = true
    let h = harness()
    h.device.values.appInfo?.bundleID = "com.example.dev"
    func state() async throws -> String? {
      _ = try await diagnostics(h)
      return h.log.debugLines.last { $0.hasPrefix("Diagnostics") }
    }
    let sdk = "Diagnostics: \(SDKVersion.identity)"
    await h.start(config, enabled: false)
    var line = try await state()
    XCTAssertEqual(
      line,
      "\(sdk), collection is off until the app calls setEnabled(true), no registered install is known, "
        + "no settings from the server, 1 warnings")
    try await h.adto.setEnabled(true)
    await h.sceneActive()
    line = try await state()
    XCTAssertEqual(
      line, "\(sdk), collection is on, the install is registered, the settings are from the server, 1 warnings")
    try await h.adto.setEnabled(false)
    line = try await state()
    XCTAssertEqual(line?.contains("off, because the app called setEnabled(false)"), true)
    await h.relaunch()
    h.disk[.sdkState] = ""
    await h.start(config)
    line = try await state()
    XCTAssertEqual(line?.contains("off, because the saved choice can't be read"), true)
    for name in ["com.example", "acme", Harness.config.apiKey] {
      XCTAssertFalse(h.log.debugLines.contains { $0.contains(name) }, name)
    }
  }
}
