import XCTest

@testable import AdtoSDK

/// What can come between the steps of a registration: a no, a yes, the return to the
/// app, the end of the app, a disk that fails. In every order the server must see one
/// install with one attempt id, and nothing after a no.
final class InstallOrderTests: XCTestCase {
  private static let id = "00000002-0000-4000-8000-000000000000"
  private static let ok = FakeServer.Reply.wire("install-verdict-organic")
  /// What the first request gets. All later ones work.
  private static let firstAnswers: [FakeServer.Reply] = [ok, .error(503, "down"), .fails(.dns), .error(400, "no")]

  private func harness(_ first: FakeServer.Reply = ok, _ wiring: Wiring = .installAndStandIns) -> Harness {
    let h = Harness(wiring: wiring)
    h.saveSettings()
    h.server.reply(to: FakeServer.installs, first, Self.ok)
    return h
  }

  private func give(_ enabled: Bool, _ h: Harness, then: @escaping @Sendable () -> Void = {}) {
    h.line.post { line in
      _ = line.core.setEnabled(enabled)
      then()
    }
  }

  /// Opens the app, lets it take some steps, and then does `act`. Tries every number
  /// of steps until the work is over before.
  private func sweep(
    _ first: FakeServer.Reply, wiring: Wiring = .installAndStandIns, enabled: Bool = true,
    file: StaticString = #filePath, line: UInt = #line, _ act: (Harness) async throws -> Void
  ) async throws {
    for steps in 0..<400 {
      let h = harness(first, wiring)
      await h.start(enabled: enabled)
      let failures = testRun?.failureCount ?? 0
      if !enabled { await h.sceneActive() }
      h.jobs.pause()
      if enabled { h.starts.sceneActive() } else { give(true, h) }
      var isOver = false
      for _ in 0..<steps where !h.jobs.step() { isOver = true }
      try await act(h)
      if testRun?.failureCount != failures { return XCTFail("after \(steps) steps", file: file, line: line) }
      if isOver { return XCTAssertGreaterThan(steps, 20, file: file, line: line) }
    }
    XCTFail("the work never ended", file: file, line: line)
  }

  /// Registered, with one attempt id in all requests.
  private func checkRegistered(_ h: Harness, file: StaticString = #filePath, line: UInt = #line) {
    let ids = h.server.attemptIDs
    XCTAssertEqual(ids.count, 1, "attempt ids", file: file, line: line)
    XCTAssertEqual(h.savedInstall?["install_attempt_id"]?.string, ids.first, file: file, line: line)
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"), file: file, line: line)
    XCTAssertEqual(h.savedInstall?["install_id"], .string(Self.id), file: file, line: line)
    XCTAssertEqual(h.savedState?["install_id"], .string(Self.id), file: file, line: line)
  }

  // MARK: - A no

  func testANoAtEveryStepAndAYesLater() async throws {
    for first in Self.firstAnswers {
      try await sweep(first) { h in
        let sent = Locked(0)
        give(false, h) { [server = h.server] in sent.withLock { $0 = server.requests.count } }
        h.jobs.resume()
        await h.settle()
        await h.advance(120_000)
        XCTAssertEqual(h.server.requests.count, sent.withLock { $0 }, "something left after the no")
        // Nothing of it hangs on the end of a try that nobody writes down.
        XCTAssertNotEqual(h.savedInstall?["status"], .string("pending"))
        h.server.reply(to: FakeServer.installs, Self.ok)
        give(true, h)
        await h.advance(120_000)
        checkRegistered(h)
      }
    }
  }

  func testANoAndAYesInOneTurnAtEveryStep() async throws {
    // The first request can also be one after the yes, and a 400 would end that try.
    for first in Self.firstAnswers where first.status != 400 {
      try await sweep(first) { h in
        let heard = h.listenForInstalls()
        give(false, h)
        give(true, h)
        h.jobs.resume()
        await h.settle()
        await h.advance(120_000)
        checkRegistered(h)
        XCTAssertLessThanOrEqual(h.server.installs.count, first.status == 200 && first.failure == nil ? 1 : 2)
        XCTAssertEqual(heard.withLock { $0.count }, 1)
      }
    }
  }

  func testANoAfterANoAndAYesStaysANo() async throws {
    try await sweep(Self.ok) { h in
      let sent = Locked(0)
      give(false, h)
      give(true, h)
      give(false, h) { [server = h.server] in sent.withLock { $0 = server.requests.count } }
      h.jobs.resume()
      await h.settle()
      await h.advance(120_000)
      XCTAssertEqual(h.server.requests.count, sent.withLock { $0 })
      XCTAssertNotEqual(h.savedInstall?["status"], .string("pending"))
    }
  }

  func testANoDuringEveryRead() async throws {
    let reads: [FakeDevice.Read] = [
      .installDates, .appInfo, .osVersion, .deviceID, .hardware, .screen, .connectionType, .displaySettings,
    ]
    for read in reads {
      let h = harness()
      let hold = h.device.hold(read)
      await h.open()
      try await h.adto.setEnabled(false)
      await h.settle()
      XCTAssertEqual(hold.waiting, 0, "\(read): the phone is asked nothing after a no")
      // At once, not when the read is over.
      if read == .installDates {
        XCTAssertNil(h.savedInstall, "without the date nobody could tell whose file it is")
      } else {
        XCTAssertEqual(h.savedInstall?["status"], .string("failed"), "\(read)")
        XCTAssertEqual(h.savedInstall?["last_error"], .string("interrupted"), "\(read)")
      }
      try await h.adto.setEnabled(true)
      await h.settle()
      XCTAssertEqual(h.server.installs.count, 0, "\(read)")
      hold.release()
      await h.settle()
      XCTAssertEqual(h.server.installs.count, 1, "\(read)")
      checkRegistered(h)
      XCTAssertEqual(h.savedInstall?["attempt"], .int(read == .installDates ? 1 : 2), "\(read)")
      let old = h.server.installs[0]
      XCTAssertEqual(old["previous_error"], read == .installDates ? nil : .string("interrupted"))
    }
  }

  /// iOS can ask the user about the pasteboard, and that question can stay open.
  func testANoWhileTheSignalsOfTheTapAreRead() async throws {
    let claims = FakeClaims(isHeld: true)
    let h = harness(Self.ok, claims.wiring)
    await h.open()
    XCTAssertEqual(h.savedInstall?["status"], .string("pending"))
    try await h.adto.setEnabled(false)
    await h.settle()
    XCTAssertEqual(h.savedInstall?["last_error"], .string("interrupted"))
    XCTAssertEqual(h.server.installs.count, 0)
    claims.hold.release()
    try await h.adto.setEnabled(true)
    await h.settle()
    checkRegistered(h)
    XCTAssertEqual(h.server.installs.count, 1)
  }

  func testANoDuringTheWaitForTheSecondRequest() async throws {
    for first in [FakeServer.Reply.error(503, "down"), .error(401, "stale_timestamp"), .fails(.timeout)] {
      let h = harness(first)
      await h.open()
      try await h.adto.setEnabled(false)
      await h.advance(120_000)
      XCTAssertEqual(h.server.installs.count, 1)
      XCTAssertNotEqual(h.savedInstall?["status"], .string("pending"))
      try await h.adto.setEnabled(true)
      await h.settle()
      checkRegistered(h)
      XCTAssertEqual(h.server.installs.count, 2)
    }
  }

  func testANoWhileATimerWaitsForTheNextTry() async throws {
    let h = harness()
    h.server.reply(to: FakeServer.installs, .fails(.dns), .fails(.dns), Self.ok)
    await h.open()
    await h.advance(1_000)
    XCTAssertEqual(h.server.installs.count, 2)
    // The start has some of its own, for a moment.
    await h.advance(5_000)
    XCTAssertNotEqual(h.time.timersMs, [])
    try await h.adto.setEnabled(false)
    XCTAssertEqual(h.time.timersMs, [])
    await h.becameActive()
    await h.advance(3_600_000)
    XCTAssertEqual(h.server.installs.count, 2)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 3, "a yes does not wait")
    checkRegistered(h)
  }

  /// The no and the timer at the same moment.
  func testATimerWhoseTimeIsUpWhenANoComes() async throws {
    let h = harness(.error(503, "down"))
    h.server.reply(to: FakeServer.installs, .error(503, "down"))
    await h.open()
    await h.advance(1_000)
    let endedAt = h.server.requests(to: FakeServer.installs)[1].sentAtMs
    await h.advance(endedAt + 29_999 - h.time.wallMs())
    h.jobs.pause()
    give(false, h)
    XCTAssertTrue(h.time.fireDue(within: 1))
    h.jobs.resume()
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 2)
  }

  func testANoBeforeTheRequestLeaves() async throws {
    for isStarted in [false, true] {
      let h = harness()
      let hold =
        isStarted ? h.server.holdConnection(to: FakeServer.installs) : h.server.holdStart(of: FakeServer.installs)
      await h.open()
      let id = h.savedInstall?["install_attempt_id"]
      try await h.adto.setEnabled(false)
      hold.release()
      await h.advance(60_000)
      XCTAssertEqual(h.server.installs.count, 0)
      XCTAssertEqual(h.savedInstall?["last_error"], .string("interrupted"))
      try await h.adto.setEnabled(true)
      await h.settle()
      XCTAssertEqual(h.server.installs.count, 1)
      XCTAssertEqual(h.server.installs.first?["install_attempt_id"], id, "the server may have it all the same")
      checkRegistered(h)
    }
  }

  // MARK: - An answer after a no

  func testAnAnswerAfterANoIsSaved() async throws {
    let claims = FakeClaims()
    let h = harness(Self.ok, claims.wiring)
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    let heard = h.listenForInstalls()
    try await h.adto.setEnabled(false)
    hold.release()
    await h.settle()
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    XCTAssertEqual(h.savedState?["install_id"], .string(Self.id))
    XCTAssertEqual(h.savedState?["enabled"], .bool(false))
    XCTAssertEqual(heard.withLock { $0.count }, 1)
    XCTAssertFalse(claims.entries.contains("registered"), "that part may not work after a no")
    try await h.adto.setEnabled(true)
    await h.advance(120_000)
    XCTAssertEqual(h.server.installs.count, 1)
    await h.relaunch()
    await h.open()
    await h.advance(120_000)
    XCTAssertEqual(h.server.installs.count, 0)
  }

  func testAnAnswerAfterANoAndAYes() async throws {
    for first in Self.firstAnswers {
      let h = harness(first)
      let hold = h.server.holdAnswers(to: FakeServer.installs)
      await h.open()
      try await h.adto.setEnabled(false)
      try await h.adto.setEnabled(true)
      await h.settle()
      XCTAssertEqual(h.server.installs.count, 1, "the first try still runs")
      hold.release()
      await h.settle()
      checkRegistered(h)
      XCTAssertEqual(h.server.installs.count, first.status == 200 && first.failure == nil ? 1 : 2)
    }
  }

  func testAFailureAfterANoIsSavedAsInterrupted() async throws {
    let h = harness(.error(400, "invalid_request"))
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    try await h.adto.setEnabled(false)
    hold.release()
    await h.advance(120_000)
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(h.savedInstall?["status"], .string("failed"))
    XCTAssertEqual(h.savedInstall?["last_error"], .string("interrupted"))
  }

  // MARK: - Who waits for the install

  /// Events wait for the try, but not after a no.
  func testTheWaitOfABatchEndsWithANo() async throws {
    let h = harness()
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    let ended = Locked(0)
    await h.core { core in
      for _ in 0..<2 {
        let wait = core.slots.install.beforeEvents(generation: core.generation)
        core.start { _ in
          await wait()
          ended.withLock { $0 += 1 }
        }
      }
    }
    await h.settle()
    XCTAssertEqual(ended.withLock { $0 }, 0)
    try await h.adto.setEnabled(false)
    await h.settle()
    XCTAssertEqual(ended.withLock { $0 }, 2)
    // One of the generation before gets no wait at all.
    try await h.adto.setEnabled(true)
    await h.core { core in
      let wait = core.slots.install.beforeEvents(generation: core.generation - 1)
      core.start { _ in
        await wait()
        ended.withLock { $0 += 1 }
      }
    }
    await h.settle()
    XCTAssertEqual(ended.withLock { $0 }, 3)
    hold.release()
  }

  func testABatchAfterANoAndAYesWaitsForTheRightTry() async throws {
    let h = harness(.error(400, "no"))
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.settle()
    XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 0)
    hold.release()
    await h.settle()
    let batch = h.server.requests(to: "/api/v1/events").first?.body?.object
    XCTAssertEqual(batch?["install_id"], .string(Self.id))
  }

  // MARK: - Two yeses, two returns

  func testTwoYesesRegisterOnce() async throws {
    try await sweep(Self.ok, enabled: false) { h in
      give(true, h)
      h.starts.becameActive()
      h.jobs.resume()
      await h.settle()
      await h.advance(120_000)
      XCTAssertEqual(h.server.installs.count, 1)
      XCTAssertEqual(h.server.pings.count, 1)
      checkRegistered(h)
    }
  }

  func testAReturnToTheAppAtEveryStepRegistersOnce() async throws {
    for first in Self.firstAnswers {
      try await sweep(first) { h in
        h.starts.becameActive()
        h.starts.becameActive()
        h.jobs.resume()
        await h.settle()
        await h.advance(120_000)
        guard first.status != 400 else { return XCTAssertEqual(h.server.installs.count, 1) }
        XCTAssertEqual(h.server.installs.count, first.status == 200 && first.failure == nil ? 1 : 2)
        checkRegistered(h)
      }
    }
  }

  // MARK: - The app is closed

  func testTheAppIsClosedAtEveryStep() async throws {
    for first in Self.firstAnswers {
      try await sweep(first) { h in
        h.process.close()
        h.jobs.resume()
        await h.settle()
        let before = h.server.attemptIDs
        h.server.reply(to: FakeServer.installs, Self.ok)
        await h.relaunch()
        await h.open()
        await h.advance(120_000)
        XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
        XCTAssertEqual(h.savedState?["install_id"], .string(Self.id))
        let after = h.server.attemptIDs
        XCTAssertLessThanOrEqual(before.union(after).count, 1, "attempt ids")
      }
    }
  }

  /// Between two writes of one step too.
  func testTheAppIsClosedAfterEveryFileOperation() async {
    var writes = 0
    for number in 1..<100 {
      let h = harness()
      await h.start()
      h.disk.forgetOperations()
      let isCut = Locked(false)
      h.disk.after(operation: number) { [process = h.process] in
        isCut.withLock { $0 = true }
        process.close()
      }
      await h.sceneActive()
      let before = h.server.attemptIDs
      guard isCut.withLock({ $0 }) else {
        XCTAssertGreaterThan(writes, 3)
        return
      }
      writes += 1
      await h.relaunch()
      await h.open()
      await h.advance(120_000)
      XCTAssertEqual(h.savedInstall?["status"], .string("tracked"), "\(number)")
      XCTAssertEqual(h.savedInstall?["install_id"], .string(Self.id), "\(number)")
      XCTAssertEqual(h.savedState?["install_id"], .string(Self.id), "\(number)")
      let after = h.server.attemptIDs
      XCTAssertLessThanOrEqual(before.union(after).count, 1, "\(number)")
    }
    XCTFail("the operations never ended")
  }

  func testEveryFileOperationFailsOnce() async {
    for number in 1..<100 {
      let h = harness(.error(503, "down"))
      await h.start()
      h.disk.forgetOperations()
      h.disk.fail(operation: number)
      await h.sceneActive()
      await h.advance(120_000)
      let count = h.disk.operations.count
      let id = await h.core { $0.installID }
      XCTAssertEqual(id, Self.id, "\(number)")
      var ids = h.server.attemptIDs
      await h.relaunch()
      await h.open()
      await h.advance(120_000)
      ids.formUnion(h.server.attemptIDs)
      XCTAssertEqual(ids.count, 1, "\(number)")
      XCTAssertEqual(h.savedInstall?["status"], .string("tracked"), "\(number)")
      XCTAssertEqual(h.savedState?["install_id"], .string(Self.id), "\(number)")
      if number > count { return XCTAssertGreaterThan(count, 3) }
    }
    XCTFail("the operations never ended")
  }

  // MARK: - A start without a screen

  func testAStartInTheBackgroundRegistersNothing() async {
    let h = harness()
    await h.start()
    await h.becameActive()
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.advance(3_600_000)
    XCTAssertEqual(h.server.lines, [])
    XCTAssertNil(h.savedInstall)
    XCTAssertEqual(h.device.reads, [])
    await h.close()
  }

  /// The id is known from the file of the install alone, as after another AdTo SDK.
  func testAStartInTheBackgroundSendsEventsOfARegisteredInstall() async {
    let h = harness()
    h.disk[.install] = SavedInstall.text(
      "tracked", agoMs: 0, ["install_id": .string("i-1"), "package_first_install_ts": .int(1_798_000_000_000)])
    await h.start()
    XCTAssertEqual(h.savedState?["install_id"], .string("i-1"))
    h.adto.trackEvent("a")
    _ = h.call { await $0.flush() }
    await h.settle()
    XCTAssertEqual(h.server.lines, ["POST /api/v1/events"])
    XCTAssertEqual(h.server.requests.first?.body?.object?["install_id"], .string("i-1"))
  }

  func testWhatCountsAsRegisteredBefore() async {
    let day: Int64 = 86_400_000
    let cases: [(String?, Bool)] = [
      (nil, false), ("broken", false), (SavedInstall.text("tracked", agoMs: 0), true),
      (SavedInstall.text("tracked", agoMs: 0, ["package_first_install_ts": .int(1_798_000_000_000)]), true),
      (SavedInstall.text("tracked", agoMs: 0, ["package_first_install_ts": .int(1)]), false),
      (SavedInstall.text("pending", agoMs: 0), false), (SavedInstall.text("failed", agoMs: 0), false),
      (SavedInstall.text("abandoned", agoMs: day), false), (SavedInstall.text("abandoned", agoMs: 14 * day), true),
    ]
    for (text, expected) in cases {
      let h = harness()
      h.disk[.install] = text
      await h.start()
      let answer = Locked(Bool?.none)
      await h.core { core in
        let job = core.slots.install.registeredBefore()
        core.start { _ in
          let isRegistered = await job()
          answer.withLock { $0 = isRegistered }
        }
      }
      await h.settle()
      XCTAssertEqual(answer.withLock { $0 }, expected, text ?? "no file")
      XCTAssertEqual(h.disk[.install], text, "nothing is written")
    }
  }

  /// The file can have come with a backup of another phone, whose id no event may
  /// name.
  func testAStartInTheBackgroundSendsNothingWhenThePhoneDoesNotTellItsDate() async {
    for isLate in [false, true] {
      let h = harness()
      h.disk[.install] = SavedInstall.text(
        "tracked", agoMs: 0, ["install_id": .string("i-1"), "package_first_install_ts": .int(1_798_000_000_000)])
      h.disk[.sdkState] = #"{"install_id":"i-1"}"#
      let hold = isLate ? h.device.hold(.installDates) : nil
      if !isLate { h.device.values.installDates = InstallDates(libraryCreatedMs: 1) }
      await h.start()
      h.adto.trackEvent("a")
      _ = h.call { await $0.flush() }
      await h.advance(60_000)
      XCTAssertEqual(h.server.lines, [])
      XCTAssertEqual(h.savedState?["install_id"], .string("i-1"), "it may well be this phone's")
      hold?.release()
      await h.sceneActive()
      XCTAssertEqual(h.server.installs.count, 0)
      XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 1)
    }
  }

  private func withABackupOfAnotherPhone() -> Harness {
    let h = harness()
    h.disk[.install] = SavedInstall.text(
      "tracked", agoMs: 0, ["install_id": .string("other-phone"), "package_first_install_ts": .int(5)])
    h.disk[.sdkState] = #"{"install_id":"other-phone"}"#
    return h
  }

  /// A report between the start and the first try would name it.
  func testTheIdOfAnotherPhoneIsForgottenBeforeTheFirstScreen() async throws {
    let h = withABackupOfAnotherPhone()
    await h.start()
    let id = await h.core { $0.installID }
    XCTAssertNil(id)
    XCTAssertNil(h.savedState?["install_id"])
    XCTAssertEqual(h.server.lines, [])
    await h.sceneActive()
    checkRegistered(h)

    // Not after a no: nothing changes then.
    let other = withABackupOfAnotherPhone()
    let hold = other.device.hold(.installDates)
    await other.start()
    try await other.adto.setEnabled(false)
    hold.release()
    await other.settle()
    XCTAssertEqual(other.savedState?["install_id"], .string("other-phone"))
  }

  /// A look that ends after a no changes nothing.
  func testANoAtEveryStepOfAStartInTheBackgroundKeepsTheStateAsItWas() async throws {
    var forgotten = 0
    for steps in 0..<60 {
      let h = withABackupOfAnotherPhone()
      h.jobs.pause()
      h.adto.initialize(Harness.config)
      var isOver = false
      for _ in 0..<steps where !h.jobs.step() { isOver = true }
      let atTheNo = Locked(String?.none)
      h.line.post { line in
        let id = line.core.state.installID
        atTheNo.withLock { $0 = id }
        _ = line.core.setEnabled(false)
      }
      h.jobs.resume()
      await h.settle()
      let id = atTheNo.withLock { $0 }
      let now = await h.core { $0.state.installID }
      XCTAssertEqual(now, id, "after \(steps) steps")
      if id == nil { forgotten += 1 }
      if isOver { return XCTAssertTrue(0 < forgotten && forgotten < steps, "\(forgotten) of \(steps)") }
    }
    XCTFail("the work never ended")
  }

  /// The phone answers the start only after the first try has registered it.
  func testALateDateDoesNotForgetTheNewId() async {
    let h = withABackupOfAnotherPhone()
    let late = h.device.hold(.installDates)
    await h.start()
    h.device.hold(.installDates).release()
    await h.sceneActive()
    checkRegistered(h)
    late.release()
    await h.settle()
    checkRegistered(h)
  }

  /// Before the first unlock no file can be read.
  func testAStartWithLockedFilesWritesNothing() async {
    let h = harness()
    h.disk[.install] = SavedInstall.text("tracked", agoMs: 0, ["install_id": .string("i-1")])
    h.disk[.sdkState] = #"{"install_id":"i-1"}"#
    let files = [h.disk[.install], h.disk[.sdkState]]
    h.disk.failReads(of: .install)
    h.disk.failReads(of: .sdkState)
    await h.start()
    h.adto.trackEvent("a")
    await h.advance(60_000)
    XCTAssertEqual(h.server.lines, [])
    XCTAssertEqual([h.disk[.install], h.disk[.sdkState]], files)
    // Unlocked and opened.
    h.disk.failReads(of: .install, false)
    h.disk.failReads(of: .sdkState, false)
    await h.sceneActive()
    XCTAssertEqual(h.server.installs.count, 0)
    XCTAssertEqual(h.disk[.install], files[0])
  }

  /// An id that was read before a no must not be written after it.
  func testANoWhileTheStartInTheBackgroundReadsThePhone() async throws {
    let h = harness()
    h.disk[.install] = SavedInstall.text("tracked", agoMs: 0, ["install_id": .string("i-1")])
    let hold = h.device.hold(.installDates)
    await h.start()
    h.adto.trackEvent("a")
    try await h.adto.setEnabled(false)
    hold.release()
    await h.advance(60_000)
    XCTAssertNil(h.savedState?["install_id"])
    XCTAssertEqual(h.server.lines, [])
    // The first try finds it later.
    try await h.adto.setEnabled(true)
    await h.sceneActive()
    XCTAssertEqual(h.savedState?["install_id"], .string("i-1"))
    XCTAssertEqual(h.server.installs.count, 0)
  }

  /// After a yes the settings come first. Until then nothing starts a try.
  func testNothingStartsATryWhileAYesWaitsForTheSettings() async throws {
    let h = Harness(wiring: .installAndStandIns)
    h.server.reply(to: "/api/v1/sdk-config", .fails(.dns))
    h.server.reply(to: FakeServer.installs, .fails(.dns))
    await h.open()
    await h.advance(32_000)
    let sent = h.server.installs.count
    await h.advance(60_000)
    XCTAssertEqual(h.server.installs.count, sent)
    try await h.adto.setEnabled(false)
    let hold = h.server.holdAnswers(to: "/api/v1/sdk-config")
    try await h.adto.setEnabled(true)
    await h.core { $0.slots.install.retry(force: true) }
    await h.settle()
    XCTAssertEqual(h.server.installs.count, sent)
    hold.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.count, sent + 1)
  }

  /// The choice may have been a no, so nothing from before this yes is used.
  func testAYesOverAChoiceThatCannotBeReadRegisters() async throws {
    let h = harness()
    h.disk[.sdkState] = #"{"enabled":false,"install_id":"old"}"#
    h.disk.failReads(of: .sdkState)
    await h.open()
    XCTAssertEqual(h.server.lines, [])
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 1)
    checkRegistered(h)
  }

  // MARK: - The late signals

  func testTheLateSignalsAreAskedOnlyInALaunchThatRegisteredNothing() async {
    let claims = FakeClaims()
    let h = harness(Self.ok, claims.wiring)
    await h.open()
    XCTAssertEqual(claims.entries, ["signals", "registered"])
    await h.relaunch()
    await h.open()
    XCTAssertEqual(claims.entries, ["signals", "registered", "late"])
  }

  func testTheAppHearsEachAnswerOnce() async {
    let h = harness(.error(503, "down"))
    let early = h.listenForInstalls()
    await h.open()
    await h.advance(120_000)
    let late = h.listenForInstalls()
    await h.settle()
    XCTAssertEqual(early.withLock { $0.map(\.installId) }, [Self.id])
    XCTAssertEqual(late.withLock { $0.map(\.installId) }, [Self.id])
    await h.relaunch()
    let next = h.listenForInstalls()
    await h.open()
    XCTAssertEqual(next.withLock { $0.count }, 0, "it was told in the launch that registered it")
  }
}
