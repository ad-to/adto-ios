import XCTest

@testable import AdtoSDK

/// What can come between the steps of the late signals: a no, a yes, the end of the
/// app, an install that is registered anew.
final class ClaimOrderTests: XCTestCase {
  private static let link = Claims.link

  private func harness() -> Harness {
    let h = Harness.withALink()
    h.device.values.appleAdsToken = Claims.token
    h.server.reply(to: Claims.anyPath, Claims.upgraded)
    return h
  }

  private func post(_ enabled: Bool, _ h: Harness, then: @escaping @Sendable () -> Void = {}) {
    h.line.post { line in
      _ = line.core.setEnabled(enabled)
      then()
    }
  }

  // MARK: - A no while the question is open

  func testANoEndsTheReadAndAYesStartsANewOne() async throws {
    for read in [FakeDevice.Read.pasteboardHasLink, .pasteboardChangeCount, .pasteboardLink] {
      let h = harness()
      let question = h.device.hold(read)
      await h.open()
      XCTAssertEqual(question.waiting, 1, "\(read)")
      try await h.adto.setEnabled(false)
      await h.settle()
      XCTAssertEqual(question.waiting, 0, "\(read)")
      XCTAssertFalse(h.time.timersMs.contains(LateClaims.pasteboardLimitMs), "nobody waits any more")
      let reads = h.device.reads.count
      question.release()
      await h.advance(60_000)
      XCTAssertEqual(h.device.reads.count, reads, "\(read): nothing more is asked of the phone")
      XCTAssertEqual(h.server.requests(to: FakeServer.installs).count, 0)
      try await h.adto.setEnabled(true)
      await h.settle()
      XCTAssertEqual(h.server.installs.map { $0["clipboard_url"] }, [.string(Self.link)], "\(read)")
      XCTAssertEqual(h.device.count(of: read), 2)
    }
  }

  /// The old read ends after the new one has begun, with another link.
  func testAnAnswerFromBeforeANoIsNotTakenForTheNewOne() async throws {
    let h = harness()
    let question = h.device.hold(.pasteboardLink)
    await h.open()
    h.jobs.pause()
    post(false, h)
    post(true, h)
    h.jobs.resume()
    await h.settle()
    XCTAssertEqual(question.waiting, 1)
    XCTAssertEqual(h.server.installs.count, 0, "the new try waits for the new read")
    question.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.map { $0["clipboard_url"] }, [.string(Self.link)])
  }

  /// A try from before a no comes to its end when the new one has read the pasteboard.
  func testATryFromBeforeANoTakesNothing() async throws {
    let h = harness()
    let token = h.device.hold(.appleAdsToken)
    await h.open(Claims.withToken)
    let state = InstallState(status: .pending, attemptID: "a", attempt: 1, createdAtMs: 0)
    let old = await h.core { $0.slots.claims.signals(for: state, generation: $0.generation) }
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.device.count(of: .pasteboardLink), 2)
    let signals = await old()
    XCTAssertEqual(signals, InstallSignals())
    token.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.map { $0["clipboard_url"] }, [.string(Self.link)])
    XCTAssertEqual(h.server.claims.count, 0)
  }

  func testAfterTheRegistrationANoEndsTheQuestionForGood() async throws {
    let h = harness()
    let question = h.device.hold(.pasteboardLink)
    await h.open()
    await h.advance(6_000)
    XCTAssertEqual(h.server.installs.count, 1)
    try await h.adto.setEnabled(false)
    await h.settle()
    XCTAssertEqual(question.waiting, 0)
    question.release()
    try await h.adto.setEnabled(true)
    await h.advance(60_000)
    XCTAssertEqual(h.server.claims.count, 0)
    XCTAssertEqual(h.device.count(of: .pasteboardLink), 1)
    XCTAssertEqual(h.device.count(of: .clearPasteboard), 0)
  }

  // MARK: - A no around the requests

  func testANoAroundTheClaimOfALateLink() async throws {
    enum Part: CaseIterable { case start, connection, answer }
    for part in Part.allCases {
      let h = harness()
      let path = Claims.path(Claims.id)
      let hold =
        switch part {
        case .start: h.server.holdStart(of: path)
        case .connection: h.server.holdConnection(to: path)
        case .answer: h.server.holdAnswers(to: path)
        }
      let question = h.device.hold(.pasteboardLink)
      await h.open()
      let heard = h.listenForInstalls()
      await h.advance(6_000)
      question.release()
      await h.settle()
      XCTAssertEqual(hold.waiting, 1)
      try await h.adto.setEnabled(false)
      hold.release()
      await h.advance(60_000)
      let hasLeft = part == .answer
      XCTAssertEqual(h.server.claims.count, hasLeft ? 1 : 0, "\(part)")
      XCTAssertEqual(heard.withLock { $0.count }, hasLeft ? 2 : 1, "\(part)")
      XCTAssertEqual(h.device.count(of: .clearPasteboard), 0, "\(part): after a no the phone is left alone")
    }
  }

  func testAnInstallThatIsAnsweredAfterANoIsFollowedByNothing() async throws {
    let h = harness()
    h.server.reply(to: FakeServer.installs, Claims.credited)
    let answer = h.server.holdAnswers(to: FakeServer.installs)
    await h.open(Claims.withToken)
    try await h.adto.setEnabled(false)
    let reads = h.device.reads.count
    answer.release()
    await h.advance(60_000)
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    XCTAssertEqual(h.device.reads.count, reads)
    XCTAssertEqual(h.server.claims.count, 0)
    // The write that says so also says that the token went with it, so nothing is left.
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true))
    try await h.adto.setEnabled(true)
    await h.relaunch()
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claims.count, 0)
  }

  func testANoStopsTheClearing() async throws {
    let h = harness()
    h.server.reply(to: FakeServer.installs, Claims.credited)
    let answer = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    let count = h.device.hold(.pasteboardChangeCount)
    answer.release()
    await h.settle()
    XCTAssertEqual(count.waiting, 1)
    try await h.adto.setEnabled(false)
    count.release()
    await h.settle()
    XCTAssertEqual(h.device.values.pasteboardLink, Self.link)
    XCTAssertEqual(h.device.count(of: .clearPasteboard), 0)
  }

  // MARK: - At every step

  /// Opens the app, lets it take some steps, and then does `act`. Tries every number of
  /// steps until the work is over before.
  private func sweep(
    _ questionMs: Int64, file: StaticString = #filePath, line: UInt = #line, _ act: (Harness) async throws -> Void
  ) async throws {
    for steps in 0..<600 {
      let h = harness()
      let question = h.device.hold(.pasteboardLink)
      if questionMs == 0 { question.release() }
      await h.start(Claims.withToken)
      let failures = testRun?.failureCount ?? 0
      if questionMs == 0 {
        h.jobs.pause()
        h.starts.sceneActive()
      } else {
        await h.sceneActive()
        await h.advance(questionMs)
        h.jobs.pause()
        question.release()
      }
      var isOver = false
      for _ in 0..<steps where !h.jobs.step() { isOver = true }
      try await act(h)
      if testRun?.failureCount != failures { return XCTFail("after \(steps) steps", file: file, line: line) }
      if isOver { return XCTAssertGreaterThan(steps, 10, file: file, line: line) }
    }
    XCTFail("the work never ends", file: file, line: line)
  }

  func testANoAtEveryStep() async throws {
    for questionMs in [0, 10_000] as [Int64] {
      try await sweep(questionMs) { h in
        let sent = Locked(0)
        let reads = Locked([FakeDevice.Read]())
        post(false, h) { [server = h.server, device = h.device] in
          sent.withLock { $0 = server.requests.count }
          reads.withLock { $0 = device.answered }
        }
        h.jobs.resume()
        await h.advance(60_000)
        XCTAssertEqual(h.server.requests.count, sent.withLock { $0 }, "something left after the no")
        XCTAssertEqual(h.device.answered, reads.withLock { $0 }, "the phone was asked something after the no")
        XCTAssertNotEqual(h.savedInstall?["status"], .string("pending"))
        post(true, h)
        await h.advance(60_000)
        await h.relaunch()
        await h.open(Claims.withToken)
        XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
        XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true))
      }
    }
  }

  func testANoAndAYesInOneTurnAtEveryStep() async throws {
    for questionMs in [0, 10_000] as [Int64] {
      try await sweep(questionMs) { h in
        post(false, h)
        post(true, h)
        h.jobs.resume()
        await h.advance(60_000)
        XCTAssertEqual(h.server.installs.count, 1)
        XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
        XCTAssertLessThanOrEqual(h.server.claims.count, 1)
        if questionMs == 0 {
          let sent = h.server.installs.map { $0["clipboard_url"] } + h.server.claimBodies.map { $0["clipboard_url"] }
          XCTAssertTrue(sent.contains(.string(Self.link)), "the link is lost")
        }
        await h.relaunch()
        await h.open(Claims.withToken)
        XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true))
      }
    }
  }

  /// The end of the app at any moment costs at most a repeated claim of the token.
  func testTheEndOfTheAppAtEveryStep() async throws {
    for questionMs in [0, 10_000] as [Int64] {
      try await sweep(questionMs) { h in
        h.process.close()
        h.jobs.resume()
        await h.settle()
        let installs = h.server.installs
        await h.relaunch()
        await h.advance(120_000)
        await h.open(Claims.withToken)
        await h.advance(120_000)
        XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
        XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true))
        let ids = Set((installs + h.server.installs).compactMap { $0["install_attempt_id"]?.string })
        XCTAssertEqual(ids.count, 1)
        XCTAssertLessThanOrEqual(h.server.claims.count, 1)
      }
    }
  }

  /// What can't be written counts until the app is closed. The next launch claims again.
  func testAFlagThatCannotBeSaved() async {
    let h = harness()
    h.disk[.install] = SavedInstall.text("tracked", agoMs: 1_000, ["install_id": .string("one")])
    h.disk.failWrites(of: .install)
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claims.count, 1)
    await h.relaunch()
    h.disk.failWrites(of: .install, false)
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claims.count, 1)
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(true))
  }

  // MARK: - An install that the server lost

  /// The user answers while the install is registered anew, or after that. The link is
  /// claimed for the new one.
  func testALateLinkBelongsToTheInstallThatCountsNow() async {
    for isAnswered in [false, true] {
      let h = harness()
      let question = h.device.hold(.pasteboardLink)
      await h.open()
      await h.advance(6_000)
      XCTAssertEqual(h.server.installs.count, 1)
      h.server.reply(to: FakeServer.installs, Claims.answer(id: "new"))
      let answer = h.server.holdAnswers(to: FakeServer.installs)
      if isAnswered { answer.release() }
      await h.core { $0.slots.install.recover(Claims.id) }
      await h.settle()
      question.release()
      await h.settle()
      XCTAssertEqual(h.server.claims.count, isAnswered ? 1 : 0)
      answer.release()
      await h.settle()
      XCTAssertEqual(h.server.claims.map(\.path), [Claims.path("new")])
      XCTAssertEqual(h.server.installs.map { $0["clipboard_url"] }, [nil, nil])
    }
  }

  /// The server ignores a link in such a registration, so it goes as a claim.
  func testALateLinkIsNotInTheNextTryOfARecovery() async {
    let h = harness()
    let question = h.device.hold(.pasteboardLink)
    await h.open()
    await h.advance(6_000)
    h.server.reply(
      to: FakeServer.installs, .error(503, "down"), .error(503, "down"), Claims.answer(id: "new"))
    await h.core { $0.slots.install.recover(Claims.id) }
    await h.advance(2_000)
    question.release()
    await h.advance(30_000)
    XCTAssertEqual(h.server.installs.map { $0["clipboard_url"] }, [nil, nil, nil, nil])
    XCTAssertEqual(h.server.claims.map(\.path), [Claims.path("new")])
    XCTAssertEqual(h.server.claimBodies, [Claims.linkClaim])
  }

  /// The server knows the link already, with the first install or as a claim for it.
  func testALinkThatWasSentIsNotClaimedForTheNewInstall() async {
    for isLate in [false, true] {
      let h = harness()
      h.server.reply(to: Claims.anyPath, Claims.unchanged)
      let question = h.device.hold(.pasteboardLink)
      if !isLate { question.release() }
      await h.open()
      await h.advance(6_000)
      question.release()
      await h.settle()
      XCTAssertEqual(h.server.installs.map { $0["clipboard_url"] }, [isLate ? nil : .string(Self.link)])
      XCTAssertEqual(h.server.claims.count, isLate ? 1 : 0)
      h.server.reply(to: FakeServer.installs, Claims.answer(id: "new"))
      await h.core { $0.slots.install.recover(Claims.id) }
      await h.advance(30_000)
      XCTAssertEqual(h.server.installs.count, 2)
      XCTAssertEqual(h.server.claims.count, isLate ? 1 : 0)
    }
  }

  /// The phone still has an id from before, but no record says that its install is
  /// registered.
  func testAnIdFromBeforeGetsNoClaimWhileTheInstallIsRegistered() async {
    for record in [nil, SavedInstall.text("failed", agoMs: 86_400_000, ["install_id": .string("old")])] {
      let h = harness()
      h.disk[.sdkState] = #"{"install_id":"old"}"#
      h.disk[.install] = record
      let question = h.device.hold(.pasteboardLink)
      let answer = h.server.holdAnswers(to: FakeServer.installs)
      await h.open()
      await h.advance(6_000)
      XCTAssertEqual(h.server.installs.count, 1)
      let id = await h.core { $0.installID }
      XCTAssertEqual(id, "old")
      question.release()
      await h.settle()
      XCTAssertEqual(h.server.claims.map(\.path), [])
      answer.release()
      await h.settle()
      XCTAssertEqual(h.server.claims.map(\.path), [Claims.path(Claims.id)])
    }
  }

  /// The clock of the phone is wrong, so the claim is signed again. Meanwhile the install
  /// got a new id.
  func testAClaimIsNotSentAgainForAnInstallThatIsGone() async {
    let h = harness()
    h.disk[.install] = SavedInstall.text("tracked", agoMs: 1_000, ["install_id": .string("one")])
    h.server.aheadMs = 3_600_000
    h.server.reply(to: Claims.anyPath, .error(401, "stale_timestamp"))
    h.server.reply(to: FakeServer.installs, Claims.answer(id: "two"))
    let answer = h.server.holdAnswers(to: Claims.path("one"))
    h.server.tellsTime = false
    await h.open(Claims.withToken)
    XCTAssertEqual(h.server.claims.count, 1)
    h.server.tellsTime = true
    await h.core { core in
      core.registrar?.store.startAgain(insteadOf: "one", nowMs: 0)
      core.state.setInstallID("two")
    }
    answer.release()
    await h.settle()
    XCTAssertEqual(h.server.claims.map(\.path), [Claims.path("one")])
  }
}
