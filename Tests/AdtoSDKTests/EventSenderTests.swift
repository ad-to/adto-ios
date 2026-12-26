import Foundation
import XCTest

@testable import AdtoSDK

/// What a batch of events looks like on the wire, and what the answer does.
final class EventSenderTests: XCTestCase {
  private static let events = "/api/v1/events"

  private func opened(_ wiring: Wiring = .standIns, _ change: (inout AdtoConfig) -> Void = { _ in }) async -> Harness {
    let h = Harness(wiring: wiring)
    var config = Harness.config
    change(&config)
    await h.start(config)
    await h.sceneActive()
    return h
  }

  private func body(_ h: Harness, _ number: Int = 0) -> JsonObject? {
    let requests = h.server.requests(to: Self.events)
    return number < requests.count ? requests[number].body?.object : nil
  }

  private func sent(_ h: Harness) -> [JsonObject] {
    h.server.requests(to: Self.events).flatMap { $0.body?.object?["events"]?.array?.compactMap(\.object) ?? [] }
  }

  func testTheWholeEvent() async throws {
    let h = await opened()
    await h.core { core in
      core.state.setLastOpen(
        LastOpen(slug: "spring", clickID: "click_0001", openedAtMs: 1_798_100_000_000, clockGapMs: nil))
    }
    h.adto.identify(customerId: "c-1")
    h.adto.trackEvent("tapped")
    await h.settle()
    let queued = try XCTUnwrap(h.disk.events.last)
    let session = await h.core { $0.sessionID }
    XCTAssertEqual(
      queued["client_timestamp"], .string("2026-12-25T12:00:00.000Z"))
    XCTAssertEqual(queued[ServerClock.eventGapKey], .int(0))
    XCTAssertEqual(queued["customer_id"], .string("c-1"))
    XCTAssertEqual(queued["session_id"], .string(session))
    XCTAssertEqual(queued["open_slug"], .string("spring"))
    XCTAssertEqual(queued["open_click_id"], .string("click_0001"))
    XCTAssertEqual(queued["open_at"], .string("2026-12-24T08:13:20.000Z"))

    let flush = h.call { await $0.flush() }
    await h.settle()
    XCTAssertTrue(flush.isDone)
    let request = try XCTUnwrap(h.server.requests(to: Self.events).first)
    XCTAssertEqual(request.headers["x-adto-sdk"], SDKVersion.identity)
    XCTAssertEqual(body(h)?["device_id"], .string("0A1B2C3D-0000-4000-8000-000000000001"))
    XCTAssertEqual(body(h)?["install_id"], h.disk[.sdkState].flatMap { Json($0)?.object?["install_id"] })
    let onTheWire = try XCTUnwrap(sent(h).last)
    XCTAssertNil(onTheWire[ServerClock.eventGapKey], "a note of the SDK")
    XCTAssertEqual(onTheWire["client_event_id"], queued["client_event_id"])
    XCTAssertEqual(h.disk.events, [])
  }

  func testNoDeviceIdWithoutTheDeviceTier() async {
    let h = await opened { $0.collect = Set() }
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.settle()
    XCTAssertNotNil(body(h))
    XCTAssertNil(body(h)?["device_id"])
    XCTAssertFalse(h.device.reads.contains(.deviceID))
  }

  func testABatchGoesWithoutADeviceIdThatDoesNotCome() async {
    let h = await opened()
    _ = h.device.hold(.deviceID)
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.advance(1_499)
    XCTAssertNil(body(h))
    await h.advance(1)
    XCTAssertNotNil(body(h))
    XCTAssertNil(body(h)?["device_id"])
  }

  /// The body is made when it is signed. An id that was read before the last
  /// wait would be the old one.
  func testTheInstallIdIsTheOneOfTheMomentWhenItIsSent() async {
    let h = await opened()
    let id = h.device.hold(.deviceID)
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.settle()
    await h.core { $0.state.setInstallID("install-new") }
    id.release()
    await h.settle()
    XCTAssertEqual(body(h)?["install_id"], .string("install-new"))
  }

  /// The state file can miss the id: it could not be written, or an older SDK kept
  /// it elsewhere.
  func testTheInstallPartKnowsAnIdThatTheStateDoesNot() async {
    let log = SlotLog()
    for (saved, sent) in [(nil as String?, "known"), ("saved", "saved")] {
      let h = Harness(
        wiring: Wiring { core in Slots(install: Install(log, core, id: "known"), telemetry: Telemetry(core)) })
      await h.open()
      await h.core { $0.state.setInstallID(saved) }
      h.adto.trackEvent("a")
      _ = h.call { await $0.flush() }
      await h.settle()
      XCTAssertEqual(body(h)?["install_id"], .string(sent))
      XCTAssertFalse(log.entries.contains("retry true"), "there is nothing to register")
    }
  }

  /// The first events of a first launch carry the id of the install that is just
  /// being registered.
  func testTheFirstEventsWaitForTheInstall() async {
    let h = Harness()
    let answer = h.server.holdAnswers(to: "/api/v1/app-installs")
    await h.start()
    h.adto.trackEvent("early")
    await h.sceneActive()
    XCTAssertEqual(h.server.requests(to: Self.events).count, 0)
    answer.release()
    await h.settle()
    XCTAssertEqual(sent(h).count, 1)
    XCTAssertNotNil(body(h)?["install_id"])
  }

  /// Whatever keeps the install part from answering, the events don't wait for it
  /// for ever, and neither does the app that called `flush`.
  func testEventsDoNotWaitForEverForTheInstall() async {
    let log = SlotLog()
    let never = Hold()
    let h = Harness(
      wiring: Wiring { core in Slots(install: Install(log, core, wait: never), telemetry: Telemetry(core)) })
    await h.open()
    h.adto.trackEvent("a")
    let flush = h.call { await $0.flush() }
    await h.advance(44_999)
    XCTAssertFalse(flush.isDone)
    XCTAssertNil(body(h))
    await h.advance(1)
    XCTAssertTrue(flush.isDone)
    XCTAssertEqual(sent(h).count, 1)
    XCTAssertEqual(h.disk.events, [])
    XCTAssertFalse(log.entries.contains("retry true"), "its try may still be running")
  }

  /// The app that called `flush` hears at the no, and what comes after a new yes does
  /// not stand behind the old batch.
  func testANoEndsTheWaitForTheInstall() async throws {
    let log = SlotLog()
    let never = Hold()
    let h = Harness(
      wiring: Wiring { core in Slots(install: Install(log, core, wait: never), telemetry: Telemetry(core)) })
    await h.open()
    h.adto.trackEvent("a")
    let flush = h.call { await $0.flush() }
    await h.advance(10_000)
    try await h.adto.setEnabled(false)
    await h.settle()
    XCTAssertTrue(flush.isDone)
    XCTAssertEqual(sent(h).count, 0)
    try await h.adto.setEnabled(true)
    h.adto.trackEvent("b")
    _ = h.call { await $0.flush() }
    await h.advance(45_000)
    XCTAssertEqual(sent(h).map { $0["event_name"] }, [.string("b")])
  }

  // MARK: - The clock

  func testTimesAreMovedToTheServersClock() async {
    let h = Harness(wiring: .standIns)
    h.server.aheadMs = 3 * 3_600_000
    await h.start()
    h.adto.trackEvent("early")
    await h.sceneActive()
    XCTAssertEqual(sent(h).first?["client_timestamp"], .string("2026-12-25T15:00:00.000Z"))
  }

  /// A refusal for the time is not followed by a second request at once: the
  /// queue sends the events again, on the right time.
  func testARefusalForTheTimeWaitsForTheNextFlush() async {
    let h = Harness(wiring: .standIns)
    h.server.tellsTime = false
    await h.open()
    h.server.tellsTime = true
    h.server.aheadMs = 3 * 3_600_000
    h.server.answer { [server = h.server] request in
      request.path == Self.events && server.requests(to: Self.events).count == 1
        ? .error(401, "stale_timestamp") : nil
    }
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.settle()
    XCTAssertEqual(h.server.requests(to: Self.events).count, 1)
    XCTAssertEqual(h.disk.events.count, 1)
    await h.advance(EventQueue.flushIntervalMs)
    let requests = h.server.requests(to: Self.events)
    XCTAssertEqual(requests.count, 2)
    XCTAssertEqual(requests.last?.signedAt, h.server.nowMs / 1_000)
    XCTAssertEqual(sent(h).last?["client_timestamp"], .string("2026-12-25T15:00:00.000Z"))
    XCTAssertEqual(h.disk.events.count, 0)
  }

  // MARK: - Answers

  func testWhichAnswersKeepTheEvents() async {
    for (reply, isKept) in [
      (FakeServer.Reply.json("{}"), false), (.json("{}", status: 202), false), (.error(400, "bad"), false),
      (.error(413, "large"), false), (.error(401, "key"), true), (.error(408, "slow"), true),
      (.error(429, "many"), true), (.error(500, "x"), true), (.fails(.connection), true), (.fails(.timeout), true),
    ] {
      let h = await opened()
      h.server.reply(to: Self.events, reply)
      h.adto.trackEvent("a")
      _ = h.call { await $0.flush() }
      await h.settle()
      XCTAssertEqual(h.disk.events.count, isKept ? 1 : 0, "\(reply)")
    }
  }

  /// The sign-in page of a Wi-Fi network or the gateway of a company has not taken them,
  /// and does not speak for AdTo when it says no.
  func testAnAnswerThatIsNotFromAdToKeepsTheEventsForTheNextFlush() async {
    for status in [200, 302, 400, 403, 404, 413, 503] {
      let h = await opened()
      h.server.tellsTime = false
      h.server.reply(to: Self.events, .json("<html>sign in</html>", status: status))
      h.adto.trackEvent("a")
      let flush = h.call { await $0.flush() }
      await h.settle()
      XCTAssertTrue(flush.isDone, "\(status)")
      XCTAssertEqual(h.disk.events.count, 1, "\(status)")
      await h.advance(EventQueue.flushIntervalMs - 1)
      XCTAssertEqual(h.server.requests(to: Self.events).count, 1, "\(status): not at once")
      await h.advance(1)
      XCTAssertEqual(h.server.requests(to: Self.events).count, 2, "\(status)")
      XCTAssertEqual(h.disk.events.count, 1, "\(status)")

      // The same refusal from AdTo itself is for good.
      h.server.tellsTime = true
      h.server.reply(to: Self.events, .error(403, "forbidden"))
      await h.advance(EventQueue.flushIntervalMs)
      XCTAssertEqual(h.server.requests(to: Self.events).count, 3, "\(status)")
      XCTAssertEqual(h.disk.events.count, 0, "\(status)")
    }
  }

  func testTheInstallHearsFromTheAnswer() async {
    let log = SlotLog()
    let wiring = Wiring { core in Slots(install: Install(log, core), telemetry: Telemetry(core)) }
    for (reply, id, expected) in [
      (FakeServer.Reply.json("{}"), nil as String?, ["wait", "retry true"]), (.json("{}"), "i", ["wait"]),
      (.json(#"{"action":"reregister"}"#), "i", ["wait", "recover i"]),
      // One or the other: the server names no install that the batch did not name.
      (.json(#"{"action":"reregister"}"#), nil, ["wait", "retry true"]),
      (.error(400, "bad"), nil, ["wait"]), (.fails(.connection), nil, ["wait"]),
    ] {
      let h = Harness(wiring: wiring)
      await h.open()
      await h.core { $0.state.setInstallID(id) }
      log.empty()
      h.server.reply(to: Self.events, reply)
      h.adto.trackEvent("a")
      _ = h.call { await $0.flush() }
      await h.settle()
      XCTAssertEqual(log.entries, expected, "\(reply) \(id ?? "-")")
    }
  }

  /// The install can get a new id while a batch with the old one is on its way.
  /// The part must see that the answer is about the old one.
  func testTheInstallHearsWhichIdWasRefused() async {
    let log = SlotLog()
    for (sent, now, expected) in [
      ("old" as String?, "new" as String?, ["recover old"]), ("old", nil, ["recover old"]), (nil, "new", []),
      (nil, nil, ["retry true"]),
    ] {
      let h = Harness(
        wiring: Wiring { core in Slots(install: Install(log, core), telemetry: Telemetry(core)) })
      await h.open()
      await h.core { $0.state.setInstallID(sent) }
      h.server.reply(to: Self.events, .json(#"{"action":"reregister"}"#))
      let answer = h.server.holdAnswers(to: Self.events)
      h.adto.trackEvent("a")
      _ = h.call { await $0.flush() }
      await h.settle()
      log.empty()
      await h.core { $0.state.setInstallID(now) }
      answer.release()
      await h.settle()
      XCTAssertEqual(log.entries, expected, "\(sent ?? "-"), then \(now ?? "-")")
    }
  }

  /// The batch had left before the no. What the server says about the install then
  /// is no reason to register, not even after a new yes.
  func testTheInstallHearsNothingFromAnAnswerAfterANo() async throws {
    let log = SlotLog()
    for id in [nil, "i"] as [String?] {
      for saysYes in [false, true] {
        let h = Harness(
          wiring: Wiring { core in Slots(install: Install(log, core), telemetry: Telemetry(core)) })
        await h.open()
        await h.core { $0.state.setInstallID(id) }
        h.server.reply(to: Self.events, .json(#"{"action":"reregister"}"#))
        let answer = h.server.holdAnswers(to: Self.events)
        h.adto.trackEvent("a")
        _ = h.call { await $0.flush() }
        await h.settle()
        XCTAssertEqual(h.server.requests(to: Self.events).count, 1)
        try await h.adto.setEnabled(false)
        if saysYes { try await h.adto.setEnabled(true) }
        await h.settle()
        log.empty()
        answer.release()
        await h.settle()
        XCTAssertEqual(log.entries, [], "\(id ?? "-"), then yes: \(saysYes)")
      }
    }
  }

  /// No screen, so the install part has not started. The events of an install that
  /// is registered go out all the same.
  func testTheInstallHearsNothingFromAStartInTheBackground() async {
    let log = SlotLog()
    let wiring = Wiring { core in Slots(install: Install(log, core), telemetry: Telemetry(core)) }
    for (reply, id) in [(FakeServer.Reply.json("{}"), ""), (.json(#"{"action":"reregister"}"#), "i")] {
      let h = Harness(wiring: wiring)
      h.disk[.sdkState] = id.isEmpty ? nil : #"{"install_id":"\#(id)"}"#
      h.server.reply(to: Self.events, reply)
      await h.start()
      h.adto.trackEvent("a")
      await h.advance(60_000)
      XCTAssertEqual(h.server.lines, ["POST /api/v1/events"])
      XCTAssertEqual(h.disk.events.count, 0)
      XCTAssertEqual(log.entries, [], id)
    }
  }

  private final class Install: InstallSlot {
    let log: SlotLog
    let core: Core
    let installID: String?
    /// What events wait for.
    let wait: Hold?
    init(_ log: SlotLog, _ core: Core, id: String? = nil, wait: Hold? = nil) {
      (self.log, self.core, installID, self.wait) = (log, core, id, wait)
    }
    func collectionOn(_ cause: CollectionCause) {}
    func collectionOff() {}
    func foreground() {}
    var registeredThisProcess: Bool { false }
    func registeredBefore() -> Job<Bool> { { true } }
    func retry(force: Bool) { log.add("retry \(force)") }
    func recover(_ refusedID: String) { log.add("recover \(refusedID)") }
    func beforeEvents(generation: Int) -> Job<Void> {
      log.add("wait")
      return { [wait] in await wait?.wait() }
    }
  }

  /// The server's reasons can quote what the app sent.
  func testTheLogNamesNobody() async {
    let h = await opened { $0.debugLogging = true }
    h.server.reply(
      to: Self.events, .json(#"{"rejected":[{"index":0,"error":"c-secret is no customer"}]}"#),
      .error(400, "c-secret"))
    h.adto.identify(customerId: "c-secret")
    _ = h.call { await $0.flush() }
    await h.settle()
    h.adto.trackEvent("e-secret")
    _ = h.call { await $0.flush() }
    await h.settle()
    XCTAssertEqual(h.server.requests(to: Self.events).count, 2)
    XCTAssertEqual(h.log.debugLines.count, 2)
    XCTAssertFalse((h.log.debugLines + h.log.warnings).joined().contains("secret"))
  }

  // MARK: - A no

  /// Wherever the batch waits when the no comes, it does not go, and a yes after
  /// it does not bring it back.
  func testANoStopsABatchThatWaits() async throws {
    for place in ["install", "device id", "start", "connection"] {
      for saysYes in [false, true] {
        // The real install part, but where it would read the device id before the batch.
        let h = Harness(wiring: place == "device id" ? .standIns : .complete)
        await h.start()
        h.adto.trackEvent("before")
        await h.settle()
        let holds: [String: Hold] = [
          "install": h.server.holdAnswers(to: place == "install" ? "/api/v1/app-installs" : "-"),
          "device id": place == "device id" ? h.device.hold(.deviceID) : Hold(),
          "start": h.server.holdStart(of: place == "start" ? Self.events : "-"),
          "connection": h.server.holdConnection(to: place == "connection" ? Self.events : "-"),
        ]
        await h.sceneActive()
        XCTAssertEqual(h.server.requests(to: Self.events).count, 0, place)
        try await h.adto.setEnabled(false)
        if saysYes { try await h.adto.setEnabled(true) }
        for hold in holds.values { hold.release() }
        await h.advance(60_000)
        XCTAssertEqual(h.server.requests(to: Self.events).count, 0, "\(place), then yes: \(saysYes)")
      }
    }
  }

  /// It has left, so its answer comes. It says nothing about newer events.
  func testTheAnswerToABatchThatHadLeftChangesNothing() async throws {
    let h = await opened()
    let answers = h.server.holdAnswers(to: Self.events)
    h.adto.trackEvent("before")
    _ = h.call { await $0.flush() }
    await h.settle()
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    h.adto.trackEvent("after")
    await h.settle()
    XCTAssertEqual(h.disk.events.map { $0["event_name"] }, [.string("after")])
    answers.release()
    await h.settle()
    XCTAssertEqual(sent(h).map { $0["event_name"] }, [.string("before"), .string("after")])
  }
}
