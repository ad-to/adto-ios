import XCTest

@testable import AdtoSDK

/// The Apple Ads token when `collect` names it: with the install, or claimed by a later
/// launch until the server has it. `AppleAdsDefaultTests` has it without `collect`.
final class AppleAdsTokenTests: XCTestCase {
  private func harness(_ token: String? = Claims.token) -> Harness {
    let h = Harness.withALink(nil)
    h.device.values.appleAdsToken = token
    return h
  }

  /// An app whose install an earlier launch registered, without the token.
  private func registered(_ token: String? = Claims.token, _ fields: JsonObject = [:]) -> Harness {
    let h = harness(token)
    var all: JsonObject = ["install_id": .string("ins 1")]
    for (key, value) in fields.pairs { all[key] = value }
    h.disk[.install] = SavedInstall.text("tracked", agoMs: 86_400_000, all)
    return h
  }

  func testItIsNeverReadWhenTheListLeavesItOut() async {
    for h in [harness(), registered(), registered(Claims.token, ["asa_owed": .bool(true)])] {
      h.saveSettings(["apple_ads_token": .bool(true)])
      var config = Harness.config
      config.collect = [.deviceTier, .pasteboard]
      await h.open(config)
      XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
      XCTAssertTrue(h.server.installs.allSatisfy { $0["asa_token"] == nil })
      XCTAssertEqual(h.server.claims.count, 0)
    }
  }

  func testTheListGoesBeforeTheDashboard() async {
    let h = harness()
    h.saveSettings(["apple_ads_token": .bool(false)])
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
    let old = registered()
    old.saveSettings(["apple_ads_token": .bool(false)])
    await old.open(Claims.withToken)
    XCTAssertEqual(old.server.claimBodies, [Claims.tokenClaim])
  }

  func testATokenThatWentWithTheInstallIsNotClaimed() async {
    let h = harness()
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true))
    await h.relaunch()
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claims.count, 0)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 1)
  }

  func testATokenThatWasTooLateIsClaimedByTheNextLaunchOnce() async {
    let h = harness()
    let hold = h.device.hold(.appleAdsToken)
    await h.open(Claims.withToken)
    await h.advance(499)
    XCTAssertEqual(h.server.installs.count, 0)
    await h.advance(1)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [nil])
    hold.release()
    await h.advance(60_000)
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(false))
    XCTAssertEqual(h.server.claims.count, 0)
    await h.relaunch()
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claims.map(\.path), [Claims.path(Claims.id)])
    XCTAssertEqual(h.server.claimBodies, [Claims.tokenClaim])
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true))
    await h.relaunch()
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.requests.filter { $0.path != FakeServer.pings }.count, 0)
  }

  /// A repeated answer says that the server took an earlier request, which may have
  /// had no token.
  func testATokenInARequestThatTheServerHadAlreadyIsClaimed() async {
    let h = harness()
    h.server.reply(to: FakeServer.installs, Claims.answer(["replayed": .bool(true)]))
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(false))
    await h.relaunch()
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claimBodies, [Claims.tokenClaim])
  }

  func testWhichLaunchesClaim() async {
    let cases: [(String, JsonObject, Int)] = [
      ("tracked", [:], 1), ("tracked", ["asa_claimed": .bool(true)], 0),
      // What the other SDKs count for the store's referrer says nothing here.
      ("tracked", ["referrer_claimed": .bool(true), "referrer_launches": .int(5)], 1), ("abandoned", [:], 0),
    ]
    for (status, fields, claims) in cases {
      let h = registered(Claims.token, fields)
      if status != "tracked" { h.disk[.install] = SavedInstall.text(status, agoMs: 15 * 86_400_000) }
      await h.start(Claims.withToken)
      XCTAssertEqual(h.device.count(of: .appleAdsToken), 0, "nothing before the user sees the app")
      await h.sceneActive()
      XCTAssertEqual(h.server.claims.count, claims, "\(status) \(fields)")
      XCTAssertEqual(h.device.count(of: .appleAdsToken), claims, "\(status) \(fields)")
      XCTAssertEqual(h.server.installs.count, 0)
      if claims == 1 {
        XCTAssertTrue(h.server.requests.contains { $0.path == Claims.path("ins 1") }, "\(h.server.lines)")
      }
      if status == "tracked" {
        XCTAssertEqual(h.savedInstall?["referrer_launches"], fields["referrer_launches"] ?? .int(0))
      }
    }
  }

  func testAPhoneWithoutATokenIsAskedInEachLaunch() async {
    let h = registered(nil)
    for launch in 1...7 {
      await h.open(Claims.withToken)
      XCTAssertEqual(h.device.count(of: .appleAdsToken), launch)
      XCTAssertEqual(h.server.claims.count, 0)
      await h.relaunch()
    }
    h.device.values.appleAdsToken = Claims.token
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claims.count, 1)
  }

  /// Only the server's own word ends it, and only that it has the token or that there is
  /// no such install.
  func testWhichAnswersAreFinal() async {
    let offline = FakeServer.Reply.fails(.connection)
    let cases: [(FakeServer.Reply, tellsID: Bool, isFinal: Bool)] = [
      (Claims.unchanged, true, true), (Claims.answer(["claim": .string("rejected")]), true, true),
      (.error(404, "install_not_found"), true, true), (Claims.unchanged, false, false),
      (.error(404, "x"), false, false), (.error(302, "x"), true, false), (.error(400, "x"), true, false),
      (.error(429, "x"), true, false), (.error(503, "x"), true, false), (offline, true, false),
      // An answer that names no install is not the server's, whatever its headers say.
      (.json(#"{"ok":true}"#), true, false), (.json(#"{"install_id":" "}"#), true, false),
      (.json("a page"), true, false),
    ]
    for (reply, tellsID, isFinal) in cases {
      let h = registered()
      h.server.reply(to: Claims.anyPath, reply)
      h.server.tellsTime = tellsID
      await h.open(Claims.withToken)
      let name = "\(reply.status) \(tellsID) \(reply.body)"
      XCTAssertEqual(h.server.claims.count, 1, name)
      XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(isFinal), name)
      await h.advance(600_000)
      await h.becameActive()
      XCTAssertEqual(h.server.claims.count, 1, "not again in this launch: \(name)")
      h.server.tellsTime = true
      h.server.reply(to: Claims.anyPath, Claims.unchanged)
      await h.relaunch()
      await h.open(Claims.withToken)
      XCTAssertEqual(h.server.claims.count, isFinal ? 0 : 1, name)
      XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true), name)
    }
  }

  func testATokenThatNeverComesIsForgottenAfterHalfASecond() async {
    let h = registered()
    let hold = h.device.hold(.appleAdsToken)
    await h.open(Claims.withToken)
    await h.advance(500)
    hold.release()
    await h.settle()
    XCTAssertEqual(h.server.claims.count, 0)
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(false))
  }

  func testAClaimWaitsFifteenSecondsForItsAnswer() async {
    let h = registered()
    _ = h.server.holdAnswers(to: Claims.path("ins 1"))
    var config = Claims.withToken
    config.debugLogging = true
    await h.open(config)
    XCTAssertEqual(h.server.claims.count, 1)
    let isOver = { h.log.debugLines.contains { $0.contains("has not taken what came late") } }
    await h.advance(14_999)
    XCTAssertFalse(isOver())
    await h.advance(1)
    XCTAssertTrue(isOver())
  }

  func testANewAnswerToAClaimIsToldOnce() async {
    let h = registered()
    h.server.reply(to: Claims.anyPath, Claims.upgraded)
    let heard = h.listenForInstalls()
    await h.open(Claims.withToken)
    await h.advance(60_000)
    XCTAssertEqual(heard.withLock { $0.map(\.claim) }, ["upgraded"])
  }

  // MARK: - A no

  func testANoDuringEachPartOfAClaim() async throws {
    enum Part: CaseIterable { case read, start, connection, answer }
    for part in Part.allCases {
      let h = registered()
      let path = Claims.path("ins 1")
      let hold =
        switch part {
        case .read: h.device.hold(.appleAdsToken)
        case .start: h.server.holdStart(of: path)
        case .connection: h.server.holdConnection(to: path)
        case .answer: h.server.holdAnswers(to: path)
        }
      h.server.reply(to: Claims.anyPath, Claims.upgraded)
      let heard = h.listenForInstalls()
      await h.open(Claims.withToken)
      XCTAssertEqual(hold.waiting, 1, "\(part)")
      try await h.adto.setEnabled(false)
      await h.settle()
      if part == .read { XCTAssertEqual(hold.waiting, 0, "the phone is asked nothing after a no") }
      hold.release()
      await h.advance(60_000)
      // What has left counts, and its answer is kept.
      let hasLeft = part == .answer
      XCTAssertEqual(h.server.claims.count, hasLeft ? 1 : 0, "\(part)")
      XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(hasLeft), "\(part)")
      XCTAssertEqual(heard.withLock { $0.count }, hasLeft ? 1 : 0, "\(part)")
      try await h.adto.setEnabled(true)
      await h.settle()
      await h.relaunch()
      await h.open(Claims.withToken)
      XCTAssertEqual(h.server.claims.count, hasLeft ? 0 : 1, "\(part)")
      XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true), "\(part)")
    }
  }

  func testUnderANoNothingIsReadOrClaimed() async {
    let h = registered()
    h.disk[.sdkState] = #"{"enabled":false}"#
    await h.open(Claims.withToken)
    await h.becameActive()
    await h.advance(60_000)
    XCTAssertEqual(h.device.count(of: .appleAdsToken), 0)
    XCTAssertEqual(h.server.requests.count, 0)
  }

  // MARK: - An install that the server lost

  /// The answer about the old one says nothing about the one that takes its place.
  func testAnAnswerForAnInstallThatWasReplacedIsForNobody() async {
    let h = registered()
    h.server.reply(to: Claims.anyPath, Claims.upgraded)
    // The new one has no token: nothing of the old answer may say that it has.
    h.server.reply(to: FakeServer.installs, Claims.answer(["replayed": .bool(true)]))
    let hold = h.server.holdAnswers(to: Claims.path("ins 1"))
    let heard = h.listenForInstalls()
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claims.count, 1)
    await h.core { $0.slots.install.recover("ins 1") }
    await h.settle()
    XCTAssertEqual(h.savedInstall?["install_id"], .string(Claims.id))
    hold.release()
    await h.settle()
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(false))
    XCTAssertEqual(heard.withLock { $0.map(\.claim) }, [nil])
    await h.relaunch()
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claims.map(\.path), [Claims.path(Claims.id)])
  }

  func testAReadThatEndsAfterTheInstallWasReplacedClaimsForTheNewOne() async {
    for isAnswered in [true, false] {
      let h = registered()
      let hold = h.device.hold(.appleAdsToken)
      let answer = h.server.holdAnswers(to: FakeServer.installs)
      if isAnswered { answer.release() }
      await h.open(Claims.withToken)
      await h.core { $0.slots.install.recover("ins 1") }
      hold.release()
      await h.settle()
      XCTAssertEqual(h.server.installs.map { $0["asa_token"] }, [.string(Claims.token)])
      XCTAssertFalse(h.server.claims.contains { $0.path != Claims.path(Claims.id) }, "nothing for the old one")
      answer.release()
    }
  }
}
