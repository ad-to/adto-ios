import XCTest

@testable import AdtoSDK

/// The server no longer knows the install, as after it was restored from a backup.
final class RecoveryTests: XCTestCase {
  private static let lost = "lost-1"
  private static let new = "00000002-0000-4000-8000-000000000000"

  /// An app whose install is registered already.
  private func open(_ claims: FakeClaims = FakeClaims(), stateID: String? = lost) async -> Harness {
    let h = Harness(wiring: claims.wiring)
    h.saveSettings()
    h.disk[.install] = SavedInstall.text(
      "tracked", agoMs: 1_000,
      [
        "install_id": .string(Self.lost), "package_first_install_ts": .int(1_798_000_000_000),
        "asa_claimed": .bool(true), "referrer_claimed": .bool(true), "referrer_status": .string("not_android"),
      ])
    if let stateID { h.disk[.sdkState] = #"{"install_id":"\#(stateID)"}"# }
    await h.open()
    XCTAssertEqual(h.server.installs.count, 0)
    return h
  }

  /// Every batch is answered so.
  private func lose(_ h: Harness) {
    h.server.reply(to: "/api/v1/events", .json(#"{"accepted":1,"action":"reregister"}"#))
  }

  private func send(_ name: String, _ h: Harness) async {
    h.adto.trackEvent(name)
    _ = h.call { await $0.flush() }
    await h.settle()
  }

  private func batches(_ h: Harness) -> [Json?] {
    h.server.requests(to: "/api/v1/events").map { $0.body?.object?["install_id"] }
  }

  func testAnInstallThatTheServerLostIsRegisteredAgain() async throws {
    let claims = FakeClaims()
    let h = await open(claims)
    let heard = h.listenForInstalls()
    lose(h)
    await send("a", h)
    XCTAssertEqual(h.server.installs.count, 1)
    let body = try XCTUnwrap(h.server.installs.first)
    XCTAssertEqual(body["recovered_from"], .string(Self.lost))
    XCTAssertEqual(body["install_state"], .string("reinstall"))
    XCTAssertEqual(body["attempt"], .int(1))
    XCTAssertNil(body["previous_error"])
    XCTAssertNotNil(body["install_attempt_id"]?.string)
    XCTAssertNotEqual(body["install_attempt_id"], .string(SavedInstall.attemptID))
    XCTAssertTrue(claims.entries.contains("signals of a recovery"), "the pasteboard is left alone")
    XCTAssertFalse(claims.entries.contains("signals"))
    XCTAssertEqual(heard.withLock { $0.map(\.installId) }, [Self.new])
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(false), "that was the token of the lost one")
    XCTAssertEqual(h.savedInstall?["package_first_install_ts"], .int(1_798_000_000_000))
    XCTAssertEqual(h.savedState?["install_id"], .string(Self.new))
    // The new one is known to the server.
    h.server.reply(to: "/api/v1/events", .json(#"{"accepted":1}"#))
    await send("b", h)
    XCTAssertEqual(batches(h), [.string(Self.lost), .string(Self.new)])
    await h.relaunch()
    await h.open()
    XCTAssertEqual(h.server.installs.count, 0)
  }

  func testTheSameAnswerTwiceRegistersOnce() async {
    let h = await open()
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    lose(h)
    await send("a", h)
    XCTAssertEqual(h.server.installs.count, 1)
    await h.core { $0.slots.install.recover(Self.lost) }
    await h.settle()
    hold.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 1)
    // The answer to a batch from before.
    await h.core { $0.slots.install.recover(Self.lost) }
    await h.core { $0.slots.install.recover("never-heard-of") }
    await h.advance(60_000)
    XCTAssertEqual(h.server.installs.count, 1)
  }

  func testAServerThatStillDoesNotKnowTheInstallIsNotAskedForEver() async {
    let h = await open()
    h.server.answer { request in
      request.path == FakeServer.installs ? .json(#"{"matched":false,"install_id":"\#(Self.lost)"}"#) : nil
    }
    lose(h)
    for name in ["a", "b", "c"] { await send(name, h) }
    XCTAssertEqual(h.server.installs.count, 1, "the same id was replaced already")
  }

  func testARecoveryThatFailsGoesOnInTheNextLaunch() async {
    let claims = FakeClaims()
    let h = await open(claims)
    lose(h)
    h.server.reply(to: FakeServer.installs, .error(400, "x"))
    await send("a", h)
    XCTAssertEqual(h.server.installs.count, 1)
    let id = h.server.installs.first?["install_attempt_id"]
    XCTAssertNil(h.savedState?["install_id"])
    // The events do not name the lost one any more.
    h.server.reply(to: "/api/v1/events", .json(#"{"accepted":1}"#))
    await send("b", h)
    XCTAssertEqual(batches(h).last, .some(nil))
    await h.relaunch()
    h.server.reply(to: FakeServer.installs, .wire("install-verdict-organic"))
    await h.open()
    let again = h.server.installs.first
    XCTAssertEqual(again?["recovered_from"], .string(Self.lost))
    XCTAssertEqual(again?["install_state"], .string("reinstall"))
    XCTAssertEqual(again?["install_attempt_id"], id)
    XCTAssertEqual(again?["attempt"], .int(2))
    XCTAssertEqual(claims.entries.filter { $0 == "signals of a recovery" }.count, 2)
  }

  func testARecoveryThatFailedStartsAgainWithAYes() async throws {
    let h = await open()
    h.server.reply(to: FakeServer.installs, .error(400, "x"), .wire("install-verdict-organic"))
    await h.core { $0.slots.install.recover(Self.lost) }
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 1)
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 2)
    XCTAssertEqual(h.server.installs.last?["recovered_from"], .string(Self.lost))
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
  }

  func testTheWaitsOfARecoveryStartFromTheFirst() async {
    let h = Harness(wiring: .installAndStandIns)
    let dns = FakeServer.Reply.fails(.dns)
    h.server.reply(to: FakeServer.installs, dns, dns, dns, dns, .wire("install-verdict-organic"), dns)
    await h.open()
    for waitMs in [1_000, 30_000, 1_000, 120_000] as [Int64] { await h.advance(waitMs) }
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    await h.core { $0.slots.install.recover(Self.new) }
    await h.advance(1_000)
    XCTAssertEqual(h.server.installs.count, 7)
    await h.advance(30_000)
    XCTAssertEqual(h.server.installs.count, 8)
  }

  /// The app was closed when the new id was only in one of the two files. The old one
  /// would be refused for ever.
  func testTheIdOfTheRegistrationCountsMoreThanAnOlderOne() async {
    for isOpened in [false, true] {
      let h = Harness(wiring: .installAndStandIns)
      h.saveSettings()
      h.disk[.install] = SavedInstall.text(
        "tracked", agoMs: 0, ["install_id": .string(Self.new), "recovered_from": .string(Self.lost)])
      h.disk[.sdkState] = #"{"install_id":"\#(Self.lost)"}"#
      await h.start()
      if isOpened { await h.sceneActive() }
      await send("a", h)
      XCTAssertEqual(batches(h), [.string(Self.new)])
      XCTAssertEqual(h.savedState?["install_id"], .string(Self.new))
    }
  }

  /// The answer to the running try says what the server knows.
  func testNothingIsRecoveredWhileATryRuns() async {
    let h = Harness(wiring: .installAndStandIns)
    // The app was closed before its last write.
    h.disk[.install] = SavedInstall.text("failed", agoMs: 200_000)
    h.disk[.sdkState] = #"{"install_id":"\#(Self.lost)"}"#
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    await h.core { $0.slots.install.recover(Self.lost) }
    hold.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(h.savedInstall?["install_attempt_id"], .string(SavedInstall.attemptID))
    XCTAssertNil(h.savedInstall?["recovered_from"])
    XCTAssertEqual(h.savedState?["install_id"], .string(Self.new))
  }

  func testAfterANoNothingIsRecovered() async throws {
    let h = await open()
    try await h.adto.setEnabled(false)
    await h.core { $0.slots.install.recover(Self.lost) }
    await h.settle()
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    XCTAssertEqual(h.savedState?["install_id"], .string(Self.lost))
    XCTAssertEqual(h.server.installs.count, 0)
  }

  /// The id is in two files. A process that ends between the two writes, or one of
  /// them that fails, must not leave an install that nobody recovers.
  func testACutBetweenTheTwoWritesHealsItself() async {
    for write in 1...4 {
      let h = await open()
      lose(h)
      let cut = Locked(false)
      let hold = h.server.holdStart(of: FakeServer.installs)
      h.disk.forgetOperations()
      let process = h.process
      h.disk.after(operation: write) {
        cut.withLock { $0 = true }
        process.close()
      }
      await h.core { $0.slots.install.recover(Self.lost) }
      await h.settle()
      hold.release()
      await h.settle()
      await h.relaunch()
      await h.advance(120_000)
      h.server.answer { request in
        guard request.path == "/api/v1/events" else { return nil }
        let isKnown = request.body?.object?["install_id"] == .string(Self.new)
        return .json(isKnown ? #"{"accepted":1}"# : #"{"accepted":1,"action":"reregister"}"#)
      }
      await h.open()
      await send("a", h)
      await send("b", h)
      XCTAssertEqual(h.savedInstall?["status"], .string("tracked"), "\(write)")
      XCTAssertEqual(h.savedInstall?["recovered_from"], .string(Self.lost), "\(write)")
      XCTAssertEqual(h.savedState?["install_id"], .string(Self.new), "\(write)")
      XCTAssertTrue(cut.withLock { $0 } || write == 4, "\(write)")
    }
  }
}
