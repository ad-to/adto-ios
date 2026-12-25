import Foundation
import XCTest

@testable import AdtoSDK

final class LineTests: XCTestCase {
  // MARK: - Order

  func testCallsTakeEffectInTheOrderInWhichTheyWereMade() async throws {
    let log = SlotLog()
    let h = Harness(wiring: log.wiring)
    h.adto.initialize(Harness.config)
    h.adto.trackEvent("one")
    h.adto.identify(customerId: "c")
    h.adto.trackScreenView("s")
    h.adto.trackConversion(revenue: 2.5)
    h.adto.trackEvent("two")
    await h.settle()
    XCTAssertEqual(log.entries, ["event one", "identify c", "screen s", "conversion 2.5", "event two"])
  }

  /// The job is started inside one command, and its first step comes after the
  /// commands that were already waiting.
  func testAJobNeverRunsInTheMiddleOfACommand() async {
    let h = Harness()
    let log = SlotLog()
    h.line.post { line in
      line.core.start { line in await line.run { _ in log.add("job") } }
      log.add("end of the command")
    }
    await h.settle()
    XCTAssertEqual(log.entries, ["end of the command", "job"])
  }

  /// Every opt-out and event below is a call from one of eight threads, on the
  /// real thread pool, with nothing that slows them down.
  func testTenThousandCallsFromEightThreads() async throws {
    let producers = 8
    let callsEach = 1_250
    let log = SlotLog()
    let time = FakeTime()
    // With settings on the disk a yes starts everything in the same command.
    let disk = FakeDisk()
    var settings = SdkSettingsStore(files: disk)
    settings.load(owner: SdkSettingsStore.owner(of: Harness.config))
    settings.save(SdkSettings(), nowMs: time.wallMs())
    let seams = Seams(
      clock: time, scheduler: time, jobs: SystemJobs(),
      transport: FakeTransport(server: FakeServer(time: time), process: FakeProcess()), files: disk,
      device: FakeDevice(), log: FakeLog())
    let consent = Locked([(generation: Int, enabled: Bool)]())
    let line = AdtoLine(seams: seams, wiring: log.wiring)
    let adto = Adto(line: line)
    adto.initialize(Harness.config)
    line.post { $0.core.screenShown() }

    await withTaskGroup(of: Void.self) { group in
      for producer in 0..<producers {
        group.addTask {
          for call in 0..<callsEach {
            switch call % 10 {
            case 3:
              // As the app would call it, without waiting for it.
              line.post { line in
                _ = line.core.setEnabled(false)
                consent.withLock { $0.append((line.core.generation, false)) }
              }
            case 7:
              try? await adto.setEnabled(true)
            case 5:
              adto.receive(URL(string: "https://bob.adto.app/p\(producer)c\(call)")!)
            case 9:
              _ = await adto.isEnabled()
            default:
              adto.trackEvent("p\(producer) \(call)")
            }
          }
        }
      }
    }
    // The last command of all decides.
    async let off: Void = adto.setEnabled(false)
    try await off
    let isEnabled = await adto.isEnabled()
    XCTAssertFalse(isEnabled)

    let entries = log.entries
    // Each producer's calls in its own order. An event may be missing: another
    // producer had turned collection off.
    for producer in 0..<producers {
      let events = entries.compactMap { entry -> Int? in
        guard entry.hasPrefix("event p\(producer) ") else { return nil }
        return Int(entry.split(separator: " ")[2])
      }
      XCTAssertEqual(events, events.sorted())
      let links = entries.compactMap { entry -> Int? in
        guard entry.contains("/p\(producer)c") else { return nil }
        return Int(entry.components(separatedBy: "/p\(producer)c")[1])
      }
      XCTAssertEqual(links, Array(stride(from: 5, to: callsEach, by: 10)), "no link may be lost")
    }
    // After "off" no event until the next "on".
    var isOn = true
    var numbers: [Int] = []
    for entry in entries {
      if entry == "off" { isOn = false }
      if entry.hasPrefix("on ") { isOn = true }
      if entry.hasPrefix("event ") { XCTAssertTrue(isOn, "\(entry) came after an opt-out") }
      if entry.hasPrefix("link ") { numbers.append(Int(entry.split(separator: " ")[1]) ?? 0) }
    }
    XCTAssertFalse(isOn)
    XCTAssertEqual(numbers, Array(1...(producers * callsEach / 10)), "links keep the order in which they entered")
    // Each opt-out was one whole command.
    let generations = consent.withLock { $0.map(\.generation) }
    XCTAssertEqual(generations.count, producers * callsEach / 10)
    XCTAssertEqual(generations, Array(1...generations.count))
  }

  // MARK: - A cancelled caller

  /// Asks again and again. It gives up after ten seconds, so that a broken line
  /// is a failed test and not one that never ends.
  private func wait(until isDone: () -> Bool) async throws {
    let end = DispatchTime.now() + 10
    while !isDone() {
      if DispatchTime.now() > end { throw XCTestError(.timeoutWhileWaiting) }
      await Task.yield()
    }
  }

  func testAnOptOutCountsWhenItsCallerIsCancelledWhileItWaits() async throws {
    let h = Harness()
    await h.start()
    h.jobs.pause()
    let caller = Task { [adto = h.adto] in try await adto.setEnabled(false) }
    // The call is in the queue, and nothing runs it.
    try await wait { h.jobs.step() }
    caller.cancel()
    h.jobs.resume()
    try await caller.value
    let isEnabled = await h.adto.isEnabled()
    XCTAssertFalse(isEnabled)
  }

  func testAnOptOutCountsWhenItsCallerWasCancelledBefore() async throws {
    let h = Harness()
    await h.start()
    let caller = Task { [adto = h.adto] in
      while !Task.isCancelled { await Task.yield() }
      try await adto.setEnabled(false)
    }
    caller.cancel()
    try await caller.value
    let isEnabled = await h.core { $0.isEnabled }
    XCTAssertFalse(isEnabled)
  }

  /// Only the waiting ends. What was asked for goes on.
  func testACancelledCallerDoesNotWaitForTheAnswer() async throws {
    let log = SlotLog()
    let h = Harness(wiring: log.wiring)
    await h.start()
    let caller = Task { [adto = h.adto] in await adto.getInitialLink() }
    await h.settle()
    try await wait { !log.entries.isEmpty }
    caller.cancel()
    let link = await caller.value
    XCTAssertNil(link)

    let cancelled = Task { [adto = h.adto] in
      while !Task.isCancelled { await Task.yield() }
      return try await adto.createLink(AdtoLinkRequest(slug: "s"))
    }
    cancelled.cancel()
    do {
      _ = try await cancelled.value
      XCTFail("the caller was cancelled")
    } catch is CancellationError {
    } catch let error as AdtoError {
      // The answer may be there before the cancelled caller looks.
      XCTAssertEqual(error.type, .network)
    }
    await h.settle()
    XCTAssertEqual(log.entries, ["initialLink", "createLink s"])
  }

  // MARK: - Send permits

  private static let request = HttpRequest(
    method: "POST", url: "https://api.adto.app/api/v1/events", headers: [], body: Data("{}".utf8), timeoutMs: 10_000)

  /// Sends as every report of the SDK does.
  private func startReport(_ h: Harness) {
    h.line.post { line in
      let generation = line.core.generation
      line.core.start { line in
        guard let permit = await line.run({ $0.core.permit(for: generation) }) else { return }
        _ = try? await line.seams.transport.send(Self.request, permit: permit)
        await line.run { $0.core.finished(permit) }
      }
    }
  }

  func testNoRequestStartsAfterANo() async throws {
    let h = Harness()
    await h.start()
    let start = h.server.holdStart(of: "/api/v1/events")
    startReport(h)
    await h.settle()
    // Everything is decided, only the start is missing.
    let waiting = await h.core { $0.openPermits }
    XCTAssertEqual(waiting, 1)
    try await h.adto.setEnabled(false)
    start.release()
    await h.settle()
    XCTAssertEqual(h.server.lines, [])
    XCTAssertEqual(h.server.notSent, ["POST /api/v1/events"])
    let left = await h.core { $0.openPermits }
    XCTAssertEqual(left, 0)
  }

  /// A yes that follows the no does not bring it back either.
  func testANoAndAYesDoNotLetAnOldRequestGo() async throws {
    let h = Harness()
    await h.start()
    let start = h.server.holdStart(of: "/api/v1/events")
    startReport(h)
    await h.settle()
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    start.release()
    await h.settle()
    XCTAssertEqual(h.server.lines, [])

    startReport(h)
    await h.settle()
    XCTAssertEqual(h.server.lines, ["POST /api/v1/events"])
  }

  /// It has started and waits for its connection when the no comes.
  func testANoStopsARequestThatIsStillConnecting() async throws {
    let h = Harness()
    await h.start()
    let connection = h.server.holdConnection(to: "/api/v1/events")
    startReport(h)
    await h.settle()
    try await h.adto.setEnabled(false)
    connection.release()
    await h.settle()
    XCTAssertEqual(h.server.lines, [])
    XCTAssertEqual(h.server.notSent, ["POST /api/v1/events"])
  }

  func testARequestThatHasLeftCountsAsSent() async throws {
    let h = Harness()
    await h.start()
    let answers = h.server.holdAnswers(to: "/api/v1/events")
    startReport(h)
    await h.settle()
    try await h.adto.setEnabled(false)
    answers.release()
    await h.settle()
    XCTAssertEqual(h.server.lines, ["POST /api/v1/events"])
    XCTAssertEqual(h.server.notSent, [])
  }

  func testWorkOfAnEarlierGenerationGetsNoPermit() async throws {
    let h = Harness()
    await h.start()
    let old = await h.core { $0.generation }
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    let (isOldGone, isNewThere) = await h.core { ($0.permit(for: old) == nil, $0.permit(for: $0.generation) != nil) }
    XCTAssertTrue(isOldGone)
    XCTAssertTrue(isNewThere)
  }

  func testExactlyOneOfStartAndNoWins() async {
    for _ in 0..<2_000 {
      let permit = SendPermit()
      async let first = Task.detached { permit.begin(withdraw: {}) }.value
      async let revoked: Void = Task.detached { permit.revoke() }.value
      let hasBegun = await first
      await revoked
      XCTAssertFalse(permit.begin(withdraw: {}), "at most one request for each permit")
      _ = hasBegun
    }
    let permit = SendPermit()
    permit.revoke()
    XCTAssertFalse(permit.begin(withdraw: {}))
  }

  // MARK: - Timers

  /// The time was up and the command waits in the queue when it is cancelled.
  func testACancelledTimerNeverRuns() async {
    let h = Harness()
    let log = SlotLog()
    let timer = await h.core { $0.after(100) { _ in log.add("ran") } }
    await h.settle()
    h.line.post { [time = h.time] line in
      // Fires while this command runs, so its command is next.
      _ = time.fireDue(within: 100)
      timer.cancel()
    }
    await h.settle()
    XCTAssertEqual(log.entries, [])
  }

  // MARK: - Links

  func testLinksKeepTheirNumberAndTime() async throws {
    let log = SlotLog()
    let h = Harness(wiring: log.wiring)
    await h.start()
    h.adto.receive(URL(string: "https://bob.adto.app/one")!)
    let call = h.call { await $0.handleUrl(URL(string: "https://bob.adto.app/two")!) }
    await h.settle()
    let link = try await call.value()
    XCTAssertEqual(link?.receivedAt, IsoTime.date(ms: h.time.wallMs()))
    XCTAssertEqual(link?.inApp, true)
    XCTAssertEqual(log.entries, ["link 1 https://bob.adto.app/one", "handleUrl 2 https://bob.adto.app/two"])
  }

  func testLinksBeforeANoAreNotReported() async throws {
    let h = Harness()
    await h.start()
    h.adto.receive(URL(string: "https://bob.adto.app/one")!)
    try await h.adto.setEnabled(false)
    h.adto.receive(URL(string: "https://bob.adto.app/two")!)
    var through = await h.core { $0.discardReportsThrough }
    XCTAssertEqual(through, 1)
    // What came while the user said no is not reported after a yes either.
    try await h.adto.setEnabled(true)
    through = await h.core { $0.discardReportsThrough }
    XCTAssertEqual(through, 2)
    h.adto.receive(URL(string: "https://bob.adto.app/three")!)
    try await h.adto.setEnabled(true)
    through = await h.core { $0.discardReportsThrough }
    XCTAssertEqual(through, 2, "a second yes changes nothing")
  }

  // MARK: - The end

  func testTheLineEndsWithItsLastOwner() async {
    weak var gone: AdtoLine?
    do {
      let h = Harness()
      await h.start()
      gone = h.line
      XCTAssertNotNil(gone)
    }
    for _ in 0..<1_000 where gone != nil { await Task.yield() }
    XCTAssertNil(gone)
  }
}
