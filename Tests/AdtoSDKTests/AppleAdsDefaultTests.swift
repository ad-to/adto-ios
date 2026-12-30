import XCTest

@testable import AdtoSDK

/// The Apple Ads token when the app has no list of its own in `collect`: on by default,
/// off when the dashboard says so, and never for an install from before that default.
final class AppleAdsDefaultTests: XCTestCase {
  private static let settings = "/api/v1/sdk-config"
  private static let off: JsonObject = ["apple_ads_token": .bool(false)]
  private static let owed: JsonObject = ["asa_owed": .bool(true)]

  private func harness(_ token: String? = Claims.token) -> Harness {
    let h = Harness.withALink(nil)
    h.device.values.appleAdsToken = token
    return h
  }

  /// An install that an earlier launch left. Without more its file is what a version
  /// without the switch writes.
  private func saved(_ status: String = "tracked", _ fields: JsonObject = [:]) -> Harness {
    let h = harness()
    var all = fields
    if status == "tracked" { all["install_id"] = .string("ins 1") }
    h.disk[.install] = SavedInstall.text(status, agoMs: 86_400_000, all)
    return h
  }

  private func open(_ h: Harness) async { await h.open(Harness.config) }

  // MARK: - Who decides

  func testTheDashboardDecidesAndElseItIsOn() async {
    let cases: [(JsonObject, Bool)] = [
      ([:], true), (["apple_ads_token": .null], true), (["apple_ads_token": .bool(true)], true), (Self.off, false),
    ]
    for (fields, isRead) in cases {
      // Saved by an earlier launch, and as the server's first answer.
      for isSaved in [true, false] {
        let h = harness()
        h.disk[.serverSettings] = nil
        if isSaved {
          h.saveSettings(fields)
        } else {
          var answer = fields
          answer["app_id"] = .string("a")
          h.server.reply(to: Self.settings, .json(Json.object(answer).text))
        }
        await open(h)
        XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [isRead ? .string(Claims.token) : nil], "\(fields)")
        XCTAssertEqual(h.device.count(of: .appleAdsToken), isRead ? 1 : 0, "\(fields)")
      }
    }
  }

  func testWithoutSettingsItIsReadAndTheServerDropsItIfItMust() async {
    let h = harness()
    h.disk[.serverSettings] = nil
    h.server.reply(to: Self.settings, .error(503, "x"))
    await open(h)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
  }

  // MARK: - Later launches

  func testAnInstallThatAnOlderVersionRegisteredSendsNone() async {
    let h = saved()
    for _ in 1...3 {
      await open(h)
      XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
      XCTAssertEqual(h.server.claims.count, 0)
      await h.relaunch()
    }
  }

  func testATokenThatWentWithTheInstallIsNotClaimed() async {
    let h = harness()
    await open(h)
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true))
    XCTAssertNil(h.savedInstall?["asa_owed"])
    await h.relaunch()
    await open(h)
    XCTAssertEqual(h.server.claims.count, 0)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 1)
  }

  func testATokenThatWasTooLateIsClaimedOnce() async {
    let h = harness()
    let hold = h.device.hold(.appleAdsToken)
    await open(h)
    await h.advance(499)
    XCTAssertEqual(h.server.installs.count, 0)
    await h.advance(1)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
    XCTAssertEqual(h.savedInstall?["asa_owed"], .bool(true))
    hold.release()
    await h.relaunch()
    await open(h)
    XCTAssertEqual(h.server.claimBodies, [Claims.tokenClaim])
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true))
    XCTAssertNil(h.savedInstall?["asa_owed"])
    await h.relaunch()
    await open(h)
    XCTAssertEqual(h.server.claims.count, 0)
  }

  func testAClaimThatFailedGoesAgainInTheNextLaunch() async {
    let h = saved("tracked", Self.owed)
    h.server.reply(to: Claims.anyPath, .error(503, "x"))
    await open(h)
    XCTAssertEqual(h.server.claims.count, 1)
    XCTAssertEqual(h.savedInstall?["asa_owed"], .bool(true))
    h.server.reply(to: Claims.anyPath, Claims.unchanged)
    await h.relaunch()
    await open(h)
    XCTAssertEqual(h.server.claims.count, 1)
    XCTAssertNil(h.savedInstall?["asa_owed"])
  }

  func testTheSwitchCountsForALateTokenToo() async {
    let h = saved("tracked", Self.owed)
    h.saveSettings(Self.off)
    await open(h)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
    XCTAssertEqual(h.server.claims.count, 0)
  }

  func testAnInstallMadeWithTheSwitchOffSendsNoneAfterItIsOn() async {
    let h = harness()
    h.saveSettings(Self.off)
    await open(h)
    XCTAssertEqual(h.server.installs.count, 1)
    await h.relaunch()
    h.saveSettings(["apple_ads_token": .bool(true)])
    await open(h)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
    XCTAssertEqual(h.server.claims.count, 0)
  }

  // MARK: - An answer to an earlier request

  /// The older version's request had no token, and its install stays as it is.
  func testARegistrationThatAnOlderVersionSentOwesNone() async {
    for token in [Claims.token, nil] {
      let h = saved("failed")
      h.device.values.appleAdsToken = token
      h.server.reply(to: FakeServer.installs, Claims.answer(["replayed": .bool(true)]))
      await open(h)
      XCTAssertEqual(h.server.installs.count, 1)
      XCTAssertNil(h.savedInstall?["asa_owed"])
      h.device.values.appleAdsToken = Claims.token
      await h.relaunch()
      await open(h)
      XCTAssertEqual(h.server.claims.count, 0)
    }
  }

  func testARegistrationThatThisVersionSentWithoutItsTokenOwesIt() async {
    let h = harness(nil)
    h.server.reply(to: FakeServer.installs, .error(400, "x"))
    await open(h)
    XCTAssertEqual(h.savedInstall?["status"], .string("failed"))
    h.device.values.appleAdsToken = Claims.token
    h.server.reply(to: FakeServer.installs, Claims.answer(["replayed": .bool(true)]))
    await h.relaunch()
    await open(h)
    XCTAssertEqual(h.server.installs.count, 1)
    await h.relaunch()
    await open(h)
    XCTAssertEqual(h.server.claimBodies, [Claims.tokenClaim])
  }

  // MARK: - iOS versions where the read resets the conversion values

  func testTheFirstTryOfANewInstallReadsItOnEveryVersion() async {
    for version in ["15.8", "16.1", "16.5.1", "16.6", "18.0"] {
      let h = harness()
      h.device.values.osVersion = version
      await open(h)
      XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)], version)
    }
  }

  func testALateReadWaitsForAnIOSWithoutTheMistake() async {
    let versions: [(String?, Bool)] = [
      ("15.8.2", true), ("16.0.3", true), ("16.1", false), ("16.5.1", false), (nil, false), ("16.6", true),
      ("16.7.10", true), ("17.1", true), ("26.1", true),
    ]
    for (version, isRead) in versions {
      let h = saved("tracked", Self.owed)
      h.device.values.osVersion = version
      await open(h)
      XCTAssertEqual(h.device.count(of: .appleAdsToken), isRead ? 1 : 0, "\(version ?? "unknown")")
      XCTAssertEqual(h.server.claims.count, isRead ? 1 : 0, "\(version ?? "unknown")")
      XCTAssertEqual(h.savedInstall?["asa_owed"], isRead ? nil : .bool(true), "\(version ?? "unknown")")
    }
  }

  func testALaterTryAndAnAppFromBeforeTheSDKDoNotReadItThere() async {
    let later = saved("failed")
    let update = harness()
    update.device.values.installDates?.executableCreatedMs = 1_798_000_000_000 + 30 * 86_400_000
    for h in [later, update] {
      h.device.values.osVersion = "16.5"
      await open(h)
      XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
      XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
      XCTAssertEqual(h.savedInstall?["asa_owed"], .bool(true))
    }
    XCTAssertEqual(update.server.installs.first?["install_state"], .string("update"))
  }

  func testTheAppsOwnListReadsItThereAsBefore() async {
    let h = saved()
    h.device.values.osVersion = "16.5"
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claimBodies, [Claims.tokenClaim])
  }

  // MARK: - Consent

  func testNothingIsReadBeforeAYes() async throws {
    let h = harness()
    var config = Harness.config
    config.enabled = false
    await h.open(config)
    await h.advance(60_000)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
    XCTAssertEqual(h.server.requests.count, 0)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
  }

  func testUnderANoALateTokenIsNotReadOrClaimed() async {
    let h = saved("tracked", Self.owed)
    h.disk[.sdkState] = #"{"enabled":false}"#
    await open(h)
    await h.advance(60_000)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
    XCTAssertEqual(h.server.requests.count, 0)
  }
}
