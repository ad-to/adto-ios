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

  // MARK: - A phone that had the app before

  /// Each way to have no new install, with what makes it so.
  private var oldPhones: [(String, (Harness) -> Void)] {
    let day: Int64 = 86_400_000
    let made: Int64 = 1_798_000_000_000
    func file(_ status: String) -> (Harness) -> Void {
      { $0.disk[.install] = SavedInstall.text(status, agoMs: day) }
    }
    return [
      ("a registration that failed", file("failed")), ("one that the end of the app cut short", file("pending")),
      ("one that an older version gave up", file("abandoned")),
      ("a damaged file", { $0.disk[.install] = #"{"v":2"# }),
      ("a file of a version that wrote another one", { $0.disk[.install] = #"{"v":1}"# }),
      ("an update that brings the SDK", { $0.device.values.installDates?.executableCreatedMs = made + 2 * day }),
      (
        "such an update after a reinstall",
        {
          $0.device.values.installDates?.executableCreatedMs = made + 2 * day
          $0.device.values.installDates?.firstInstallMs = made - 90 * day
        }
      ),
      ("no install dates", { $0.device.values.installDates = nil }),
      ("no date of the build", { $0.device.values.installDates?.executableCreatedMs = nil }),
      (
        "a Documents folder from long before the build",
        { $0.device.values.installDates?.documentsCreatedMs = made - 90 * day }
      ),
    ]
  }

  func testAPhoneThatHadTheAppSendsNoneByDefault() async {
    for (name, arrange) in oldPhones {
      let h = harness()
      arrange(h)
      await open(h)
      XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil], name)
      XCTAssertEqual(h.savedInstall?["status"], .string("tracked"), name)
      XCTAssertNil(h.savedInstall?["asa_owed"], name)
      await h.relaunch()
      await open(h)
      XCTAssertEqual(h.server.claims.count, 0, name)
      XCTAssertEqual(h.device.count(of: .appleAdsToken), 0, name)
    }
  }

  func testItSendsOneWhenTheAppNamesIt() async {
    for (name, arrange) in oldPhones {
      let h = harness()
      arrange(h)
      await h.open(Claims.withToken)
      XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)], name)
      XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true), name)
    }
  }

  func testATryThatFailsCreatesNoClaimForALaterLaunch() async {
    let h = saved("failed")
    h.device.values.appleAdsToken = nil
    h.server.reply(to: FakeServer.installs, .error(400, "x"))
    await open(h)
    XCTAssertEqual(h.savedInstall?["status"], .string("failed"))
    XCTAssertNil(h.savedInstall?["asa_owed"])
    h.device.values.appleAdsToken = Claims.token
    h.server.reply(to: FakeServer.installs, Claims.answer(["replayed": .bool(true)]))
    for _ in 1...2 {
      await h.relaunch()
      await open(h)
    }
    XCTAssertEqual(h.server.claims.count, 0)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
  }

  func testAnInstallThatTheServerLostSendsNoneByDefault() async {
    for isNamed in [false, true] {
      let h = harness()
      await h.open(isNamed ? Claims.withToken : Harness.config)
      h.server.forgetRequests()
      h.server.reply(to: FakeServer.installs, Claims.answer(id: "new"))
      await h.core { $0.slots.install.recover(Claims.id) }
      await h.settle()
      XCTAssertEqual(h.server.installs.map { $0["recovered_from"] }, [.string(Claims.id)])
      XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [isNamed ? .string(Claims.token) : nil])
      XCTAssertEqual(h.device.count(of: .appleAdsToken), isNamed ? 2 : 1)
      XCTAssertNil(h.savedInstall?["asa_owed"])
    }
  }

  /// A late read that ends after another install took the place of the new one.
  func testALateTokenIsNotClaimedForTheInstallThatReplacedIt() async {
    let h = saved("tracked", Self.owed)
    let hold = h.device.hold(.appleAdsToken)
    h.server.reply(to: FakeServer.installs, Claims.answer(id: "new"))
    await open(h)
    XCTAssertEqual(hold.waiting, 1)
    await h.core { $0.slots.install.recover("ins 1") }
    await h.settle()
    hold.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
    XCTAssertEqual(h.server.claims.count, 0)
  }

  /// The same for an app that names the token, which claims it also without the mark.
  func testATokenThatTheAppAskedForIsNotClaimedForTheInstallThatReplacedIt() async {
    let h = saved("tracked")
    let first = h.device.hold(.appleAdsToken)
    h.server.reply(to: FakeServer.installs, Claims.answer(id: "new"))
    await h.open(Claims.withToken)
    XCTAssertEqual(first.waiting, 1)
    // The new registration has no token of its own, so it still wants one.
    let second = h.device.hold(.appleAdsToken)
    h.device.values.appleAdsToken = nil
    await h.core { $0.slots.install.recover("ins 1") }
    await h.settle()
    second.release()
    await h.settle()
    XCTAssertEqual(h.savedInstall?["install_id"], .string("new"))
    h.device.values.appleAdsToken = Claims.token
    first.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
    XCTAssertEqual(h.server.claims.count, 0)
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(false))
  }

  func testWithoutTheDateOfDocumentsTheOtherTwoDecide() async {
    let h = harness()
    h.device.values.installDates?.documentsCreatedMs = nil
    await open(h)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
  }

  func testAReinstallCountsAsNew() async {
    let h = harness()
    h.device.values.installDates?.firstInstallMs = 1_798_000_000_000 - 90 * 86_400_000
    await open(h)
    XCTAssertEqual(h.server.installs.map { $0["install_state"] }, [.string("reinstall")])
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
  }

  // MARK: - The start of the first try can't be saved

  func testATryThatIsNotSavedDoesNotReadTheTokenAndStillRegisters() async {
    let h = harness()
    h.device.values.osVersion = "16.5"
    h.disk.failWrites(of: .install)
    await open(h)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
    // Nothing was read, so the launch after it is the first to do so.
    h.disk.failWrites(of: .install, false)
    h.server.forgetRequests()
    await h.relaunch()
    await open(h)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 1)
  }

  func testARetryOfItInTheSameProcessIsTheNextTryOfTheSameInstall() async {
    let h = harness()
    h.device.values.osVersion = "16.5"
    h.disk.failWrites(of: .install)
    h.server.reply(to: FakeServer.installs, .error(503, "x"), .error(503, "x"), Claims.answer())
    await open(h)
    await h.advance(35_000)
    XCTAssertEqual(h.server.installs.map { $0["attempt"] }, [.int(1), .int(1), .int(2)])
    XCTAssertEqual(h.server.attemptIDs.count, 1)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
  }

  func testTheAppsOwnListReadsItInATryThatIsNotSavedToo() async {
    let h = harness()
    h.disk.failWrites(of: .install)
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
  }

  // MARK: - The mark of a new install

  func testTheMarkIsSavedBeforeTheRequestAndACrashKeepsIt() async {
    let h = harness()
    let answer = h.server.holdAnswers(to: FakeServer.installs)
    await open(h)
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(h.savedInstall?["status"], .string("pending"))
    XCTAssertEqual(h.savedInstall?["asa_owed"], .bool(true))
    h.process.close()
    answer.release()
    await h.settle()
    await h.relaunch()
    await h.advance(120_000)
    await open(h)
    XCTAssertEqual(h.server.installs.map { $0["attempt"] }, [.int(2)])
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
  }

  /// One write says both, so also a no before the answer leaves no second claim.
  func testTheTokenIsNotedInTheWriteThatSaysTracked() async throws {
    let h = harness()
    let answer = h.server.holdAnswers(to: FakeServer.installs)
    await open(h)
    try await h.adto.setEnabled(false)
    answer.release()
    await h.settle()
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true))
    XCTAssertNil(h.savedInstall?["asa_owed"])
    try await h.adto.setEnabled(true)
    await h.relaunch()
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claims.count, 0)
  }

  func testAnInstallAcceptedWithTheSwitchOffOwesNothing() async {
    let h = saved("failed", Self.owed)
    h.saveSettings(Self.off)
    await open(h)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
    XCTAssertNil(h.savedInstall?["asa_owed"])
    await h.relaunch()
    h.saveSettings(["apple_ads_token": .bool(true)])
    await open(h)
    XCTAssertEqual(h.server.claims.count, 0)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
  }

  /// The answer to the first request is lost, and the second one gets it again.
  func testASecondRequestWithTheAnswerToTheFirstStillOwesTheToken() async {
    for token in [nil, Claims.token] {
      let h = harness(token)
      h.server.reply(to: FakeServer.installs, .fails(.timeout), Claims.answer(["replayed": .bool(true)]))
      await open(h)
      await h.advance(2_000)
      XCTAssertEqual(h.server.installs.count, 2)
      XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
      XCTAssertEqual(h.savedInstall?["asa_owed"], .bool(true))
      XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(false))
      h.device.values.appleAdsToken = Claims.token
      await h.relaunch()
      await open(h)
      XCTAssertEqual(h.server.claimBodies, [Claims.tokenClaim])
      await h.relaunch()
      await open(h)
      XCTAssertEqual(h.server.claims.count, 0)
    }
  }

  // MARK: - The switch changes during a try

  /// Settings from yesterday with the switch at `isOn`. The server says the other thing
  /// once the hold is released.
  private func switching(from isOn: Bool, _ h: Harness) -> Hold {
    h.saveSettings(["apple_ads_token": .bool(isOn)])
    h.disk[.serverSettings] = h.disk[.serverSettings]?.replacingOccurrences(
      of: IsoTime.text(ms: h.time.wallMs()), with: IsoTime.text(ms: h.time.wallMs() - 86_400_000))
    h.server.reply(
      to: Self.settings, .json(#"{"app_id":"a","cache_seconds":3600,"apple_ads_token":\#(!isOn)}"#))
    return h.server.holdAnswers(to: Self.settings)
  }

  private func nextLaunchClaimsNothing(_ h: Harness) async {
    await h.relaunch()
    h.saveSettings(["apple_ads_token": .bool(true)])
    await open(h)
    XCTAssertEqual(h.server.claims.count, 0)
  }

  func testASwitchThatGoesOnDuringATryCountsForTheNextInstall() async {
    let h = harness()
    let settings = switching(from: false, h)
    let deviceID = h.device.hold(.deviceID)
    await open(h)
    settings.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 0)
    deviceID.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
    XCTAssertNil(h.savedInstall?["asa_owed"])
    await nextLaunchClaimsNothing(h)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
  }

  func testATokenIsNotSentWhenTheSwitchWentOffAfterTheRead() async {
    let h = harness()
    let settings = switching(from: true, h)
    let deviceID = h.device.hold(.deviceID)
    await open(h)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 1)
    settings.release()
    await h.settle()
    deviceID.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
    XCTAssertNil(h.savedInstall?["asa_owed"])
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(false))
    await nextLaunchClaimsNothing(h)
  }

  func testASecondRequestHasNoneWhenTheSwitchWentOffAfterTheFirst() async {
    for refusal in [FakeServer.Reply.error(503, "busy"), .error(401, "stale_timestamp")] {
      let h = harness()
      let settings = switching(from: true, h)
      h.server.reply(to: FakeServer.installs, refusal, Claims.answer())
      let answer = h.server.holdAnswers(to: FakeServer.installs)
      await open(h)
      XCTAssertEqual(h.server.installs.count, 1)
      h.server.aheadMs = 3_600_000
      settings.release()
      await h.settle()
      answer.release()
      await h.advance(2_000)
      XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token), nil], "\(refusal.status)")
      XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
      XCTAssertNil(h.savedInstall?["asa_owed"])
      XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(false))
    }
  }

  func testALateTokenIsNotClaimedWhenTheSwitchWentOffDuringTheRead() async {
    let h = saved("tracked", Self.owed)
    let settings = switching(from: true, h)
    let read = h.device.hold(.appleAdsToken)
    await open(h)
    XCTAssertEqual(read.waiting, 1)
    settings.release()
    await h.settle()
    read.release()
    await h.settle()
    XCTAssertEqual(h.server.claims.count, 0)
    XCTAssertEqual(h.savedInstall?["asa_owed"], .bool(true))
  }

  // MARK: - An answer to an earlier request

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
      ("16.7.10", true), ("17", true), ("17.1", true), ("26.1", true),
      // What can't be read counts as one with the mistake.
      ("", false), ("unknown", false), ("16", false), ("16.x", false), ("17.x", false), ("17..1", false),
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

  func testALaterTryDoesNotReadItThere() async {
    let h = saved("failed", Self.owed)
    h.device.values.osVersion = "16.5"
    await open(h)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
    XCTAssertEqual(h.savedInstall?["asa_owed"], .bool(true))
  }

  func testWithoutInstallDatesNothingSaysThatItIsNewThere() async {
    let h = harness()
    h.device.values.installDates = nil
    h.device.values.osVersion = "16.5"
    await open(h)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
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
