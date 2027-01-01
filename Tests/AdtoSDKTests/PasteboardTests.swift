import XCTest

@testable import AdtoSDK

/// The link that a user copied before the install: when it is read, what of it leaves
/// the phone, and when it goes from the pasteboard.
final class PasteboardTests: XCTestCase {
  private static let link = Claims.link

  // MARK: - Which links count

  func testOnlyAnAdtoLinkWithATapOrANameIsASignal() {
    let parser = UrlParser(
      baseUrl: "https://api.adto.app", rootDomain: "adto.app", ownDomains: ["go.brand.com"], username: "demo")
    let long = "https://demo.adto.app/a?adto_click="
    for url in [
      "https://demo.adto.app/a?adto_click=abc123", "https://demo.adto.app/a?utm_source=x&adto_click=abc123",
      "https://api.adto.app/r/demo/a?adto_click=abc123", "https://go.brand.com/a?adto_click=abc123",
      "myapp://product/42?adto_l=demo/a", long + String(repeating: "a", count: 2_048 - long.count),
    ] {
      XCTAssertTrue(PasteboardGate.accepts(url, parser), url)
    }
    for url in [
      "", "hello", "https://demo.adto.app/a", "https://demo.adto.app/a?adto_click=",
      "https://demo.adto.app/a?x=adto_click",
      "https://demo.adto.app/a?adto_click=&b=c", "https://example.com/?adto_click=abc123",
      "https://demo.adto.app/?adto_click=abc123",
      "myapp://product/42?adto_click=abc123", long + String(repeating: "a", count: 2_049 - long.count),
      "look: https://demo.adto.app/a?adto_click=abc123", "https://demo.adto.app/a?adto_click=abc123 my password is x",
      "https://demo.adto.app/a?adto_click=abc123\nmy password is x",
      "https://demo.adto.app/a?adto_click=abc123&access_token=x",
    ] {
      XCTAssertFalse(PasteboardGate.accepts(url, parser), url)
    }
  }

  // MARK: - With the registration

  func testTheLinkGoesWithTheInstallAndIsReadOnce() async {
    let h = Harness.withALink()
    await h.start()
    XCTAssertEqual(h.device.reads.filter { $0 != .installDates }, [], "nothing before the user sees the app")
    await h.sceneActive()
    XCTAssertEqual(h.server.installs.map { $0["clipboard_url"] }, [.string(Self.link)])
    XCTAssertEqual(h.device.count(of: .pasteboardLink), 1)
    await h.becameActive()
    await h.advance(60_000)
    await h.relaunch()
    await h.open()
    await h.advance(60_000)
    XCTAssertEqual(h.device.count(of: .pasteboardLink), 1)
    XCTAssertEqual(h.device.count(of: .pasteboardHasLink), 1, "later launches do not look at the pasteboard at all")
    XCTAssertEqual(h.server.claims.count, 0)
  }

  func testWithoutALinkTheUserIsNotAsked() async {
    let h = Harness.withALink(nil)
    await h.open()
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(h.device.count(of: .pasteboardHasLink), 1)
    XCTAssertEqual(h.device.count(of: .pasteboardLink), 0)
  }

  /// The app decides, else the account, else it is read.
  func testWhoDecidesWhetherItIsRead() async {
    let cases: [(collect: Set<AdtoCollection>?, account: Bool?, isRead: Bool)] = [
      (nil, nil, true), (nil, true, true), (nil, false, false), ([.pasteboard], nil, true),
      ([.pasteboard], false, true),
      ([.deviceTier], nil, false), ([.deviceTier], true, false), ([], true, false),
    ]
    for (collect, account, isRead) in cases {
      let h = Harness(wiring: .installAndStandIns)
      h.device.values.pasteboardLink = Self.link
      // The first launch: the settings come from the server.
      h.server.reply(
        to: "/api/v1/sdk-config",
        .json(#"{"app_id":"a","read_clipboard_on_install":\#(account.map(String.init) ?? "null")}"#, delayMs: 1_000))
      var config = Harness.config
      config.collect = collect
      await h.open(config)
      XCTAssertEqual(h.device.count(of: .pasteboardHasLink), 0, "the account has not answered yet")
      await h.advance(1_000)
      let name = "\(String(describing: collect)) \(String(describing: account))"
      XCTAssertEqual(h.device.count(of: .pasteboardHasLink), isRead ? 1 : 0, name)
      XCTAssertEqual(h.device.count(of: .pasteboardLink), isRead ? 1 : 0, name)
      XCTAssertEqual(h.server.installs.map { $0["clipboard_url"] }, [isRead ? .string(Self.link) : nil], name)
    }
  }

  func testOtherTextsStayOnThePhoneAndOnThePasteboard() async {
    var config = Harness.config
    config.debugLogging = true
    for text in ["https://bank.example/secret-1?adto_click=x", "https://demo.adto.app/secret-1"] {
      for isLate in [false, true] {
        let h = Harness.withALink(text)
        h.server.reply(to: FakeServer.installs, Claims.credited)
        let question = isLate ? h.device.hold(.pasteboardLink) : nil
        await h.open(config)
        await h.advance(10_000)
        question?.release()
        await h.settle()
        XCTAssertEqual(h.server.installs.count, 1)
        XCTAssertNil(h.server.installs.first?["clipboard_url"])
        XCTAssertEqual(h.server.claims.count, 0)
        XCTAssertEqual(h.device.values.pasteboardLink, text)
        XCTAssertFalse(h.server.requests.contains { ($0.body?.text ?? "").contains("secret") })
      }
    }
  }

  func testTheLinkIsNeverInALogLine() async {
    var config = Harness.config
    config.debugLogging = true
    for claim in [Claims.upgraded, .error(404, "not_found"), .fails(.dns)] {
      let h = Harness.withALink()
      h.server.reply(to: Claims.anyPath, claim)
      let question = h.device.hold(.pasteboardLink)
      await h.open(config)
      await h.advance(10_000)
      question.release()
      await h.settle()
      XCTAssertEqual(h.server.claims.count, 1)
      let lines = h.log.debugLines + h.log.warnings
      XCTAssertNotEqual(lines, [])
      for secret in ["adto_click", "abcdefgh1234", "spring", Claims.id] {
        XCTAssertFalse(lines.contains { $0.contains(secret) }, secret)
      }
    }
  }

  func testARecoveryLeavesThePasteboardAlone() async {
    let h = Harness.withALink()
    await h.open()
    await h.core { $0.slots.install.recover(Claims.id) }
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 2)
    XCTAssertNotNil(h.server.installs.dropFirst().first?["recovered_from"])
    XCTAssertNil(h.server.installs.dropFirst().first?["clipboard_url"])
    // Nor when it goes on in the next launch.
    h.server.reply(to: FakeServer.installs, .error(400, "no"))
    h.disk[.install] = SavedInstall.text("failed", agoMs: 1_000, ["recovered_from": .string("lost")])
    await h.relaunch()
    await h.open()
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(h.device.count(of: .pasteboardHasLink), 1)
  }

  // MARK: - Clearing

  private enum Meanwhile: CaseIterable {
    case nothing, copiedAfterTheRead, copiedDuringTheQuestion, countUnknownAtTheRead, countUnknownAtTheEnd
    case countNeverKnown
  }

  /// It goes from the pasteboard only when the server used it and it is still the last
  /// thing that was copied.
  func testWhatIsClearedWithTheRegistration() async {
    for meanwhile in Meanwhile.allCases {
      for isCredited in [true, false] {
        let h = Harness.withALink()
        h.server.reply(to: FakeServer.installs, isCredited ? Claims.credited : Claims.answer())
        let question = h.device.hold(.pasteboardLink)
        if [.countUnknownAtTheRead, .countNeverKnown].contains(meanwhile) {
          h.device.values.pasteboardChangeCount = nil
        }
        let answer = h.server.holdAnswers(to: FakeServer.installs)
        await h.open()
        if meanwhile == .copiedDuringTheQuestion { h.device.values.pasteboardChangeCount = 2 }
        question.release()
        await h.settle()
        XCTAssertEqual(h.server.installs.first?["clipboard_url"], .string(Self.link))
        switch meanwhile {
        case .copiedAfterTheRead: h.device.values.pasteboardChangeCount = 2
        case .countUnknownAtTheRead: h.device.values.pasteboardChangeCount = 1
        case .countUnknownAtTheEnd: h.device.values.pasteboardChangeCount = nil
        case .nothing, .copiedDuringTheQuestion, .countNeverKnown: break
        }
        answer.release()
        await h.settle()
        let isCleared = isCredited && meanwhile == .nothing
        XCTAssertEqual(h.device.count(of: .clearPasteboard), isCleared ? 1 : 0, "\(meanwhile) \(isCredited)")
        XCTAssertEqual(h.device.values.pasteboardLink, isCleared ? nil : Self.link)
        XCTAssertEqual(h.server.claims.count, 0, "it went with the install already")
      }
    }
  }

  func testWhatIsClearedWithAClaim() async {
    let namesNoInstall = FakeServer.Reply.json(#"{"claim":"upgraded"}"#)
    for reply in [Claims.upgraded, Claims.unchanged, namesNoInstall, .error(404, "not_found"), .fails(.dns)] {
      for isCopiedOver in [false, true] {
        let h = Harness.withALink()
        h.server.reply(to: Claims.anyPath, reply)
        let question = h.device.hold(.pasteboardLink)
        let answer = h.server.holdAnswers(to: Claims.path(Claims.id))
        await h.open()
        await h.advance(10_000)
        question.release()
        await h.settle()
        XCTAssertEqual(h.server.claims.count, 1)
        if isCopiedOver { h.device.values.pasteboardChangeCount = 2 }
        answer.release()
        await h.settle()
        let isCleared = reply.body == Claims.upgraded.body && !isCopiedOver
        XCTAssertEqual(h.device.count(of: .clearPasteboard), isCleared ? 1 : 0)
      }
    }
  }

  // MARK: - A late answer to the question

  /// The install waits six seconds, and what comes after that is claimed.
  func testALateLinkIsClaimedOnceAndTheNewAnswerIsTold() async {
    let h = Harness.withALink()
    h.server.reply(to: Claims.anyPath, Claims.upgraded)
    let question = h.device.hold(.pasteboardLink)
    await h.open()
    let heard = h.listenForInstalls()
    await h.advance(5_999)
    XCTAssertEqual(h.server.installs.count, 0)
    await h.advance(1)
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertNil(h.server.installs.first?["clipboard_url"])
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    await h.advance(120_000)
    question.release()
    await h.settle()
    XCTAssertEqual(h.server.claims.map(\.line), ["POST \(Claims.path(Claims.id))"])
    XCTAssertEqual(h.server.claimBodies, [Claims.linkClaim])
    XCTAssertEqual(heard.withLock { $0.map(\.claim) }, [nil, "upgraded"])
    let last = await h.core { $0.lastInstall?.matched }
    XCTAssertEqual(last, true)
    XCTAssertEqual(h.device.count(of: .clearPasteboard), 1)
    await h.becameActive()
    await h.advance(120_000)
    XCTAssertEqual(h.server.claims.count, 1)
    XCTAssertEqual(heard.withLock { $0.count }, 2)
  }

  func testAClaimThatChangesNothingIsNotTold() async {
    let h = Harness.withALink()
    h.server.reply(to: Claims.anyPath, Claims.unchanged)
    let question = h.device.hold(.pasteboardLink)
    await h.open()
    let heard = h.listenForInstalls()
    await h.advance(6_000)
    question.release()
    await h.settle()
    XCTAssertEqual(h.server.claims.count, 1)
    XCTAssertEqual(heard.withLock { $0.count }, 1)
  }

  /// The user answers while the install is on its way without the link.
  func testALinkThatComesDuringTheRegistrationIsClaimedAfterIt() async {
    let h = Harness.withALink()
    let question = h.device.hold(.pasteboardLink)
    let answer = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    await h.advance(6_000)
    XCTAssertEqual(h.server.installs.count, 1)
    question.release()
    await h.advance(1_000)
    XCTAssertEqual(h.server.claims.count, 0, "there is no install to claim it for yet")
    answer.release()
    await h.settle()
    XCTAssertEqual(h.server.claimBodies, [Claims.linkClaim])
  }

  /// The next try takes the link along. It asks nothing again and waits for nothing.
  func testATryAfterALateLinkCarriesIt() async {
    for isAnswered in [true, false] {
      let h = Harness.withALink()
      h.server.reply(to: FakeServer.installs, .error(503, "down"), .error(503, "down"), Claims.credited)
      let question = h.device.hold(.pasteboardLink)
      await h.open()
      await h.advance(8_000)
      XCTAssertEqual(h.server.installs.count, 2)
      if isAnswered { question.release() }
      await h.advance(30_000)
      XCTAssertEqual(h.server.installs.count, 3)
      XCTAssertEqual(h.server.installs.dropFirst(2).first?["clipboard_url"], isAnswered ? .string(Self.link) : nil)
      XCTAssertEqual(h.device.count(of: .pasteboardLink), 1)
      question.release()
      await h.settle()
      XCTAssertEqual(h.server.claims.count, isAnswered ? 0 : 1)
    }
  }

  /// The server had the install from a request whose answer was lost. It repeats that
  /// answer and does not look at the link, so the link is claimed.
  func testALinkThatTheServerDidNotLookAtIsClaimed() async {
    let h = Harness.withALink()
    h.server.reply(
      to: FakeServer.installs, .fails(.timeout), .fails(.timeout), Claims.answer(["replayed": .bool(true)]))
    h.server.reply(to: Claims.anyPath, Claims.upgraded)
    let question = h.device.hold(.pasteboardLink)
    await h.open()
    await h.advance(8_000)
    question.release()
    await h.advance(30_000)
    XCTAssertEqual(h.server.installs.map { $0["clipboard_url"] }, [nil, nil, .string(Self.link)])
    XCTAssertEqual(h.server.claimBodies, [Claims.linkClaim])
    XCTAssertEqual(h.device.count(of: .clearPasteboard), 1)
  }

  /// The same, but the first request had the link and the server used it.
  func testARepeatedAnswerThatCreditsTheLinkNeedsNoClaim() async {
    let h = Harness.withALink()
    h.server.reply(
      to: FakeServer.installs, .fails(.timeout),
      Claims.answer(["replayed": .bool(true), "match_source": .string("clipboard")]))
    await h.open()
    await h.advance(1_000)
    XCTAssertEqual(h.server.installs.count, 2)
    XCTAssertEqual(h.server.claims.count, 0)
    XCTAssertEqual(h.device.count(of: .clearPasteboard), 1)
  }

  // MARK: - A phone that never answers

  /// Nothing else limits this wait. An install that waits for ever would also hold
  /// back every batch of events.
  func testAReadThatNeverAnswersHoldsTheInstallForItsLimitOnly() async {
    let limits: [(FakeDevice.Read, Int64)] = [
      (.pasteboardHasLink, 6_000), (.pasteboardChangeCount, 6_000), (.pasteboardLink, 6_000), (.appleAdsToken, 500),
    ]
    for (read, limitMs) in limits {
      let h = Harness.withALink()
      h.device.values.appleAdsToken = Claims.token
      _ = h.device.hold(read)
      await h.open(Claims.withToken)
      h.adto.trackEvent("a")
      await h.flush()
      await h.advance(limitMs - 1)
      XCTAssertEqual(h.server.installs.count, 0, "\(read)")
      XCTAssertEqual(h.sentEvents.count, 0, "\(read)")
      await h.advance(1)
      XCTAssertEqual(h.server.installs.count, 1, "\(read)")
      XCTAssertEqual(h.savedInstall?["status"], .string("tracked"), "\(read)")
      XCTAssertEqual(h.sentEvents.count, 1, "\(read)")
      let isToken = read == .appleAdsToken
      XCTAssertEqual(h.server.installs.first?["asa_token"], isToken ? nil : .string(Claims.token), "\(read)")
      XCTAssertEqual(h.server.installs.first?["clipboard_url"], isToken ? .string(Self.link) : nil, "\(read)")
    }
  }
}
