import XCTest

@testable import AdtoSDK

/// When the install is tried again.
final class InstallRetryTests: XCTestCase {
  private static let ok = FakeServer.Reply.wire("install-verdict-organic")
  private static let day: Int64 = 86_400_000

  /// An app that a user opened, with an install that got these answers.
  private func open(_ replies: FakeServer.Reply..., wiring: Wiring = .installAndStandIns) async -> Harness {
    let h = Harness(wiring: wiring)
    set(replies, h)
    await h.open()
    return h
  }

  private func set(_ replies: [FakeServer.Reply], _ h: Harness) {
    let left = Locked(replies)
    h.server.answer { request in
      guard request.path == FakeServer.installs else { return nil }
      return left.withLock { $0.count > 1 ? $0.removeFirst() : $0.first }
    }
  }

  /// The first try has failed, and in a millisecond its timer brings the next.
  private func justBeforeTheRetry(_ h: Harness) async {
    await h.advance(1_000)
    let endedAt = h.server.requests(to: FakeServer.installs).last!.sentAtMs
    await h.advance(endedAt + 29_999 - h.time.wallMs())
    XCTAssertEqual(h.server.installs.count, 2)
  }

  // MARK: - In one try

  func testATryIsAtMostTwoRequests() async {
    for reply in [
      FakeServer.Reply.fails(.dns), .fails(.connection), .fails(.timeout), .fails(.tls), .error(500, "x"),
      .error(503, "x"), .error(408, "x"), .error(429, "x"),
    ] {
      let h = await open(reply)
      XCTAssertEqual(h.server.installs.count, 1)
      await h.advance(499)
      XCTAssertEqual(h.server.installs.count, 1, "at least half a second")
      await h.advance(501)
      XCTAssertEqual(h.server.installs.count, 2)
      await h.advance(28_000)
      XCTAssertEqual(h.server.installs.count, 2)
      XCTAssertEqual(h.savedInstall?["status"], .string("failed"))
      XCTAssertEqual(h.savedInstall?["attempt"], .int(1))
    }
  }

  func testARequestWaitsFifteenSeconds() async {
    let h = Harness()
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    await h.advance(14_999)
    XCTAssertEqual(h.server.installs.count, 1)
    await h.advance(1_001)
    XCTAssertEqual(h.server.installs.count, 2, "one second later at most")
    await h.advance(15_000)
    XCTAssertEqual(h.savedInstall?["last_error"], .string("timeout"))
    hold.release()
  }

  func testAShortRetryAfterIsTheWaitForTheSecondRequest() async {
    var reply = FakeServer.Reply.error(503, "busy")
    reply.headers["retry-after"] = "10"
    let h = await open(reply, Self.ok)
    await h.advance(9_999)
    XCTAssertEqual(h.server.installs.count, 1)
    await h.advance(1)
    XCTAssertEqual(h.server.installs.count, 2)
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
  }

  func testALongerRetryAfterEndsTheTryAndCountsForTheNext() async {
    var reply = FakeServer.Reply.error(429, "rate_limited")
    reply.headers["retry-after"] = "45"
    let h = await open(reply, Self.ok)
    XCTAssertEqual(h.savedInstall?["status"], .string("failed"))
    await h.advance(44_999)
    XCTAssertEqual(h.server.installs.count, 1, "the first wait would be 30 seconds")
    await h.advance(1)
    XCTAssertEqual(h.server.installs.count, 2)
    XCTAssertEqual(h.server.installs[1]["previous_error"], .string("http_429:rate_limited"))
  }

  func testAShorterRetryAfterDoesNotShortenTheWait() async {
    var reply = FakeServer.Reply.error(429, "rate_limited")
    reply.headers["retry-after"] = "11"
    let h = await open(reply, Self.ok)
    await h.advance(29_999)
    XCTAssertEqual(h.server.installs.count, 1)
    await h.advance(1)
    XCTAssertEqual(h.server.installs.count, 2)
  }

  // MARK: - The next try

  func testAnInstallThatFailedIsTriedALittleLaterAndSaysWhy() async {
    let h = await open(.fails(.dns), .fails(.dns), Self.ok)
    let heard = h.listenForInstalls()
    await h.advance(1_000)
    XCTAssertEqual(h.server.installs.count, 2)
    let none = await h.adto.currentInstall
    XCTAssertNil(none)
    await h.advance(30_000)
    let sent = h.server.installs
    guard sent.count == 3 else { return XCTFail("\(sent.count) requests") }
    XCTAssertNil(sent[0]["previous_error"])
    XCTAssertEqual(sent[2]["attempt"], .int(2))
    XCTAssertEqual(sent[2]["previous_error"], .string("dns"))
    XCTAssertEqual(sent[2]["install_attempt_id"], sent[0]["install_attempt_id"])
    XCTAssertEqual(sent[2]["created_at_client"], sent[0]["created_at_client"])
    let install = await h.adto.currentInstall
    XCTAssertEqual(install?.installId, "00000002-0000-4000-8000-000000000000")
    XCTAssertEqual(heard.withLock { $0.count }, 1)
    await h.advance(3_600_000)
    XCTAssertEqual(h.server.installs.count, 3)
  }

  func testTheWaitsGrow() async {
    let h = await open(.fails(.dns))
    for waitMs in [30_000, 120_000, 300_000, 600_000, 600_000, 600_000] as [Int64] {
      await h.advance(1_000)
      let before = h.server.installs.count
      XCTAssertEqual(before % 2, 0)
      let endedAt = h.server.requests(to: FakeServer.installs).last!.sentAtMs
      await h.advance(endedAt + waitMs - 1 - h.time.wallMs())
      XCTAssertEqual(h.server.installs.count, before, "\(waitMs)")
      await h.advance(1)
      XCTAssertEqual(h.server.installs.count, before + 1, "\(waitMs)")
    }
    XCTAssertEqual(h.server.attemptIDs.count, 1)
  }

  func testARefusalThatWouldComeAgainWaitsForTheNextLaunch() async throws {
    for (reply, reason) in [
      (FakeServer.Reply.error(400, "invalid_request"), "http_400:invalid_request"), (.error(403, "x"), "http_403:x"),
      (.json("[]"), "other"), (.json(#"{"matched":false}"#), "other"), (.json(#"{"install_id":""}"#), "other"),
    ] {
      let h = await open(reply)
      h.adto.trackEvent("a")
      let flushed = h.call { await $0.flush() }
      await h.settle()
      XCTAssertTrue(flushed.isDone)
      XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 1, "events go without the install")
      await h.becameActive()
      await h.advance(3_600_000)
      await h.becameActive()
      XCTAssertEqual(h.server.installs.count, 1, reason)
      let heard = await h.adto.currentInstall
      XCTAssertNil(heard)
      await h.relaunch()
      set([Self.ok], h)
      await h.open()
      XCTAssertEqual(h.server.installs.map { $0["previous_error"] }, [.string(reason)])
      XCTAssertEqual(h.server.installs.first?["attempt"], .int(2))
    }
  }

  /// The page of something in between also answers with 200, and could even name an
  /// install.
  func testAnAnswerThatIsNotFromTheServerCountsAsNoConnection() async {
    let page = "<html>sign in</html>"
    for (status, body) in [(200, page), (200, #"{"install_id":"i"}"#), (403, page), (404, page), (503, page)] {
      let h = Harness()
      h.server.tellsTime = false
      set([.json(body, status: status)], h)
      await h.open()
      await h.advance(29_999)
      XCTAssertEqual(h.server.installs.count, 1, "\(status): no second request")
      XCTAssertEqual(h.savedInstall?["last_error"], .string("connection"), "\(status)")
      h.server.tellsTime = true
      set([Self.ok], h)
      await h.advance(1)
      XCTAssertEqual(h.savedInstall?["status"], .string("tracked"), "\(status)")
    }
  }

  /// Or every phone would ask a server that is down at once.
  func testAnAnswerFromElsewhereLeavesTheNextTryToTheTimer() async {
    let h = Harness()
    h.server.tellsTime = false
    set([.json("bad gateway", status: 502)], h)
    await h.open()
    for _ in 0..<60 {
      await h.advance(31_000)
      await h.becameActive()
    }
    // After 30 seconds, 2, 5, 10 and 10 minutes.
    XCTAssertEqual(h.server.installs.count, 6)
  }

  /// Whoever sends it, it is a network that leads somewhere else.
  func testARedirectCountsAsNoConnectionAndWaitsForTheTimer() async {
    for isFromServer in [false, true] {
      for status in [301, 302, 307] {
        let h = Harness()
        h.server.tellsTime = isFromServer
        set([.json("", status: status)], h)
        await h.open()
        await h.advance(29_999)
        XCTAssertEqual(h.server.installs.count, 1, "\(status): no second request")
        XCTAssertEqual(h.savedInstall?["last_error"], .string("connection"), "\(status)")
        h.server.tellsTime = true
        set([Self.ok], h)
        await h.advance(1)
        XCTAssertEqual(h.server.installs.count, 2, "\(status)")
        XCTAssertEqual(h.savedInstall?["status"], .string("tracked"), "\(status)")
      }
    }
  }

  /// What stands before the server can ask for a wait too.
  func testARetryAfterCountsWhoeverSaysIt() async {
    let h = Harness()
    h.server.tellsTime = false
    var reply = FakeServer.Reply.json("busy", status: 503)
    reply.headers["retry-after"] = "45"
    set([reply, Self.ok], h)
    await h.open()
    await h.advance(44_999)
    XCTAssertEqual(h.server.installs.count, 1)
    await h.advance(1)
    XCTAssertEqual(h.server.installs.count, 2)
  }

  func testARegistrationThatWasRefusedForItsTimeIsSentWithTheRightOne() async {
    let h = Harness()
    h.server.aheadMs = 3_600_000
    h.server.answer { [server = h.server] request in
      guard request.path == FakeServer.installs, let signedAt = request.signedAt else { return nil }
      return abs(signedAt * 1_000 - server.nowMs) > 300_000 ? .error(401, "stale_timestamp") : nil
    }
    // Its answer would tell the time before.
    h.server.reply(to: "/api/v1/sdk-config", .fails(.connection))
    let hold = h.server.holdStart(of: FakeServer.pings)
    await h.open()
    XCTAssertEqual(h.server.installs.count, 2)
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    hold.release()
  }

  // MARK: - What starts one earlier

  func testComingBackStartsAnInstallAgainThatHadNoConnection() async {
    for failure in [TransportFailure.dns, .connection, .timeout, .tls] {
      let h = await open(.fails(failure), .fails(failure), .error(503, "down"))
      await h.advance(1_000)
      // The second wait is two minutes.
      await h.becameActive()
      XCTAssertEqual(h.server.installs.count, 2, "it ended just now")
    }
    let h = await open(.fails(.dns))
    await h.advance(1_000)
    await h.advance(30_000)
    await h.advance(1_000)
    XCTAssertEqual(h.server.installs.count, 4)
    let endedAt = h.server.requests(to: FakeServer.installs).last!.sentAtMs
    set([Self.ok], h)
    await h.advance(endedAt + 29_999 - h.time.wallMs())
    await h.becameActive()
    XCTAssertEqual(h.server.installs.count, 4, "it ended less than 30 seconds ago")
    await h.advance(1)
    await h.becameActive()
    XCTAssertEqual(h.server.installs.count, 5)
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    let reads = h.device.reads.count
    await h.becameActive()
    await h.advance(3_600_000)
    XCTAssertEqual(h.server.installs.count, 5)
    XCTAssertEqual(h.device.reads.count, reads, "the timer of the old wait is gone")
  }

  /// A batch that goes through or the return to the app says that the connection
  /// works, not that the server does.
  func testAnInstallThatTheServerRefusedKeepsItsWait() async {
    let h = await open(.error(503, "busy"))
    await h.advance(1_000)
    await h.advance(30_000)
    await h.advance(1_000)
    XCTAssertEqual(h.server.installs.count, 4)
    await h.advance(60_000)
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.settle()
    await h.becameActive()
    XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 1)
    XCTAssertEqual(h.server.installs.count, 4)
  }

  func testABatchThatGoesThroughStartsAnInstallAgainThatHadNoConnection() async {
    let h = await open(.fails(.dns))
    await h.advance(1_000)
    await h.advance(30_000)
    await h.advance(1_000)
    XCTAssertEqual(h.server.installs.count, 4)
    set([Self.ok], h)
    await h.advance(30_000)
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 5)
    XCTAssertEqual(h.server.installs[4]["previous_error"], .string("dns"))
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
  }

  func testWithoutForceOnlyATryWhoseTimeHasComeStarts() async {
    let h = await open(.fails(.dns))
    await h.advance(1_000)
    await h.advance(30_000)
    await h.advance(1_000)
    await h.advance(60_000)
    XCTAssertEqual(h.server.installs.count, 4)
    await h.core { $0.slots.install.retry(force: false) }
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 4)
    await h.core { $0.slots.install.retry(force: true) }
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 5)
  }

  /// Timers can stand still while the phone sleeps.
  func testComingBackStartsATryWhoseTimeHasCome() async {
    let h = await open(.error(503, "busy"))
    await justBeforeTheRetry(h)
    set([Self.ok], h)
    h.jobs.pause()
    // Its command waits behind the return.
    h.starts.becameActive()
    XCTAssertTrue(h.time.fireDue(within: 1))
    h.jobs.resume()
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 3, "started once")
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
  }

  func testNothingStartsASecondTryBesideARunningOne() async {
    let h = Harness(wiring: .installAndStandIns)
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    XCTAssertEqual(h.server.installs.count, 1)
    await h.becameActive()
    await h.core { $0.slots.install.retry(force: true) }
    await h.core { $0.slots.install.retry(force: false) }
    await h.core { $0.slots.install.recover("x") }
    try? await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 1)
    hold.release()
    await h.settle()
    await h.core { $0.slots.install.retry(force: true) }
    await h.advance(3_600_000)
    XCTAssertEqual(h.server.installs.count, 1, "it is registered")
  }

  // MARK: - Events

  func testABatchWaitsForTheTryAndCarriesItsId() async throws {
    let h = Harness(wiring: .installAndStandIns)
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    h.adto.trackEvent("a")
    let flushed = h.call { await $0.flush() }
    await h.advance(5_000)
    XCTAssertFalse(h.server.lines.contains("POST /api/v1/events"))
    hold.release()
    await h.settle()
    XCTAssertTrue(flushed.isDone)
    let batch = h.server.requests(to: "/api/v1/events").first?.body?.object
    XCTAssertEqual(batch?["install_id"], .string("00000002-0000-4000-8000-000000000000"))
  }

  func testABatchGoesWithoutTheIdWhenTheTryFails() async {
    let h = await open(.fails(.dns))
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.settle()
    XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 0)
    await h.advance(1_000)
    XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 1)
    XCTAssertNil(h.server.requests(to: "/api/v1/events").first?.body?.object?["install_id"])
    XCTAssertEqual(h.server.installs.count, 2, "that batch does not start the next try at once")
  }

  func testABatchStartsATryThatIsDueAndWaitsForIt() async {
    let h = await open(.error(503, "busy"))
    await justBeforeTheRetry(h)
    set([Self.ok], h)
    h.jobs.pause()
    // The batch comes first, and the timer after it.
    h.line.post { line in
      let wait = line.core.slots.install.beforeEvents(generation: line.core.generation)
      line.core.start { line in
        await wait()
        await line.run { $0.core.record(["type": .string("custom"), "event_name": .string("after")]) }
      }
    }
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    XCTAssertTrue(h.time.fireDue(within: 1))
    h.jobs.resume()
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 3)
    XCTAssertEqual(h.disk.events.count, 0, "it waits")
    hold.release()
    await h.settle()
    XCTAssertEqual(h.disk.events.count, 1)
  }

  func testABatchDoesNotWaitWhenNothingRuns() async {
    let h = await open(Self.ok)
    let isDone = Locked(false)
    await h.core { core in
      let wait = core.slots.install.beforeEvents(generation: core.generation)
      core.start { _ in
        await wait()
        isDone.withLock { $0 = true }
      }
    }
    await h.settle()
    XCTAssertTrue(isDone.withLock { $0 })
  }

  // MARK: - Later launches

  func testARegisteredInstallIsNeverRegisteredAgain() async {
    let h = await open(Self.ok)
    let reads = h.device.reads.count
    try? await h.adto.setEnabled(false)
    try? await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.device.reads.count, reads, "there is nothing to find out")
    let id = await h.core { $0.slots.install.installID }
    XCTAssertEqual(id, "00000002-0000-4000-8000-000000000000")
    for _ in 0..<3 {
      await h.relaunch()
      await h.open()
      await h.becameActive()
      await h.advance(60_000)
      h.time.moveWallClock(byMs: 40 * Self.day)
      XCTAssertEqual(h.server.installs.count, 0)
    }
  }

  func testALaunchSoonAfterOneThatWasClosedWaitsForItsTry() async {
    let h = Harness()
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    let id = h.server.installs.first?["install_attempt_id"]
    await h.advance(10_000)
    await h.relaunch()
    hold.release()
    await h.open()
    await h.advance(80_999)
    XCTAssertEqual(h.server.installs.count, 0, "90 seconds after it began, and one more")
    await h.becameActive()
    XCTAssertEqual(h.server.installs.count, 0)
    await h.advance(1)
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(h.server.installs.first?["install_attempt_id"], id)
    XCTAssertEqual(h.server.installs.first?["previous_error"], .string("interrupted"))
    XCTAssertEqual(h.server.installs.first?["attempt"], .int(2))
  }

  func testAnInstallThatAnOlderSDKGaveUpIsRegistered() async {
    let h = Harness()
    h.disk[.install] = SavedInstall.text(
      "abandoned", agoMs: 2 * Self.day,
      [
        "attempt": .int(10),
        "last_error": .string("AdtoError: Network error: SocketException: Failed host lookup: 'api.adto.app'"),
      ])
    await h.open()
    XCTAssertEqual(h.server.installs.first?["attempt"], .int(11))
    XCTAssertEqual(h.server.installs.first?["previous_error"], .string("dns"))
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
  }

  func testAFirstTryHasNoErrorBeforeIt() async {
    let h = Harness()
    h.disk[.install] = SavedInstall.text(
      "failed", agoMs: 0, ["attempt": .int(0), "last_error": .string("timeout")])
    await h.open()
    XCTAssertEqual(h.server.installs.first?["attempt"], .int(1))
    XCTAssertNil(h.server.installs.first?["previous_error"])
  }

  func testAnInstallThatWasGivenUpStaysSo() async {
    let h = Harness(wiring: .installAndStandIns)
    h.disk[.install] = SavedInstall.text("abandoned", agoMs: 15 * Self.day)
    await h.open()
    await h.advance(60_000)
    await h.becameActive()
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.advance(3_600_000)
    try? await h.adto.setEnabled(false)
    try? await h.adto.setEnabled(true)
    await h.advance(3_600_000)
    XCTAssertEqual(h.server.installs.count, 0)
    XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 1)
  }

  // MARK: - A backup of another phone or install

  func testAFileThatCameWithABackupRegistersThisPhone() async throws {
    let h = Harness(wiring: .installAndStandIns)
    h.disk[.install] = SavedInstall.text(
      "tracked", agoMs: 40 * Self.day,
      ["install_id": .string("other-phone"), "package_first_install_ts": .int(1_700_000_000_000)])
    h.disk[.sdkState] = #"{"install_id":"other-phone"}"#
    // Events of a start in the background must not name the other phone.
    await h.start()
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.settle()
    XCTAssertEqual(h.server.lines, [])
    await h.sceneActive()
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(h.server.installs.first?["attempt"], .int(1))
    XCTAssertNotEqual(h.server.installs.first?["install_attempt_id"], .string(SavedInstall.attemptID))
    XCTAssertNil(h.server.installs.first?["recovered_from"])
    let batch = h.server.requests(to: "/api/v1/events").first?.body?.object
    XCTAssertEqual(batch?["install_id"], .string("00000002-0000-4000-8000-000000000000"))
    XCTAssertEqual(h.savedState?["install_id"], .string("00000002-0000-4000-8000-000000000000"))
  }

  /// Also when registering fails: no event may name the other phone.
  func testTheIdOfAnotherPhoneIsForgottenAtOnce() async {
    let h = Harness(wiring: .installAndStandIns)
    h.disk[.install] = SavedInstall.text(
      "tracked", agoMs: 0, ["install_id": .string("other-phone"), "package_first_install_ts": .int(5)])
    h.disk[.sdkState] = #"{"install_id":"other-phone"}"#
    set([.fails(.dns)], h)
    await h.open()
    await h.advance(1_000)
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.settle()
    let batch = h.server.requests(to: "/api/v1/events").first?.body?.object
    XCTAssertNotNil(batch)
    XCTAssertNil(batch?["install_id"])
    XCTAssertNil(h.savedState?["install_id"])
  }

  // MARK: - Logs

  func testLogsNameNobody() async {
    var config = Harness.config
    config.debugLogging = true
    for reply in [Self.ok, .error(400, "invalid_request"), .fails(.dns, "secret text")] {
      let h = Harness()
      set([reply], h)
      await h.start(config)
      await h.sceneActive()
      await h.advance(60_000)
      let log = (h.log.debugLines + h.log.warnings).joined(separator: "\n")
      XCTAssertTrue(log.contains("install"))
      let id = h.savedInstall?["install_attempt_id"]?.string ?? "-"
      for secret in [id, "00000002-0000", "0A1B2C3D", "secret", "https"] { XCTAssertFalse(log.contains(secret), log) }
    }
  }
}
