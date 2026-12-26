import Foundation
import XCTest

@testable import AdtoSDK

final class EventQueueTests: XCTestCase {
  /// Hands each batch to the test, which says what became of it.
  private final class Sender: Sendable {
    private let state = Locked((batches: [[JsonObject]](), outcome: BatchOutcome.accepted, hold: Hold?.none))
    var batches: [[JsonObject]] { state.withLock { $0.batches } }
    var names: [[String]] { batches.map { $0.map { $0["event_name"]?.string ?? "-" } } }
    func answers(_ outcome: BatchOutcome) { state.withLock { $0.outcome = outcome } }
    func hold() -> Hold {
      let hold = Hold()
      state.withLock { $0.hold = hold }
      return hold
    }

    func send(_ batch: [JsonObject]) async -> BatchOutcome {
      let hold = state.withLock { state in
        state.batches.append(batch)
        return state.hold
      }
      await hold?.wait()
      return state.withLock { $0.outcome }
    }

    var wiring: Wiring { Wiring { _ in Slots(telemetry: Telemetry(self)) } }

    private final class Telemetry: TelemetrySlot {
      let sender: Sender
      init(_ sender: Sender) { self.sender = sender }
      func identify(_ user: AdtoUser) {}
      func logout(_ done: Answer<Void>) { done.give(()) }
      func trackEvent(_ name: String, data: [String: AdtoValue]) {}
      func trackConversion(_ conversion: AdtoConversion) {}
      func trackScreenView(_ name: String, params: [String: AdtoValue]) {}
      func sendBatch(_ events: [JsonObject], generation: Int) -> Job<BatchOutcome> {
        let sender = sender
        return { await sender.send(events) }
      }
      func collectionOff() {}
    }
  }

  private let sender = Sender()
  private lazy var h = Harness(wiring: sender.wiring)

  private func add(_ names: String...) async {
    await h.core { core in
      for name in names { core.queue.add(["type": .string("custom"), "event_name": .string(name)]) }
    }
    await h.settle()
  }

  private func startQueue() async {
    await h.core { $0.queue.start() }
    await h.settle()
  }

  private var saved: [String] { h.disk.events.map { $0["event_name"]?.string ?? "-" } }

  // MARK: - Keeping

  func testEachEventIsOneLineInOrder() async throws {
    await h.start()
    await add("a", "b")
    XCTAssertEqual(saved, ["a", "b"])
    XCTAssertEqual(h.disk[.eventQueue]?.last, "\n")
    XCTAssertEqual(sender.names, [], "nothing goes out before the start")

    let form = "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"
    let ids = h.disk.events.compactMap { $0["client_event_id"]?.string }
    XCTAssertEqual(Set(ids).count, 2)
    for id in ids { XCTAssertNotNil(id.range(of: form, options: .regularExpression), id) }
  }

  func testAnIdThatIsThereIsKept() async {
    await h.start()
    await h.core { $0.queue.add(["type": .string("custom"), "client_event_id": .string("mine-0001")]) }
    XCTAssertEqual(h.disk.events.first?["client_event_id"], .string("mine-0001"))
  }

  /// A later version can add keys. They come back to the disk, letter by letter,
  /// and go to the server.
  func testALineOfAnotherVersionStaysAsItIs() async {
    let line =
      #"{"type":"custom", "z":1.0,"new_key":{"b":[1,2],"a":"\/é"},"event_name":"old","client_event_id":"id-1"}"#
    h.disk[.eventQueue] = line + "\n"
    await h.start()
    await add("new")
    XCTAssertEqual(h.disk[.eventQueue]?.hasPrefix(line + "\n{"), true)
    await startQueue()
    let old = sender.batches.first?.first
    XCTAssertEqual(old?["client_event_id"], .string("id-1"))
    XCTAssertEqual(old?["new_key"], .object(["a": .string("/é"), "b": .array([.int(1), .int(2)])]))
  }

  func testADamagedLineDoesNotStopTheOthers() async {
    let bytes =
      Data("\u{FEFF}{\"event_name\":\"a\"}\r\n\n[1]\nnonsense\n{\"event_name\":\"b\"}\n".utf8) + [0xFF, 0x0A]
      + Data(#"{"event_name":"c","x":"#.utf8)
    h.disk.put(bytes, in: .eventQueue)
    await h.start()
    await startQueue()
    XCTAssertEqual(sender.names, [["a", "b"]])
  }

  func testAnEventThatIsTooLargeIsLeftOut() async {
    await h.start()
    // Letters that take two bytes each: the limit counts bytes.
    for letters in [16_100, 16_400] {
      await h.core { core in
        core.queue.add(["event_name": .string("big"), "blob": .string(String(repeating: "é", count: letters))])
      }
      XCTAssertEqual(saved, ["big"], "\(letters)")
      let count = await h.core { $0.queue.count }
      XCTAssertEqual(count, 1)
    }
  }

  func testTheOldestMakesRoom() async {
    h.disk[.eventQueue] = (0..<EventQueue.maxEvents).map { #"{"event_name":"e\#($0)"}"# + "\n" }.joined()
    await h.start()
    await add("new")
    XCTAssertEqual(saved.count, 1_000)
    XCTAssertEqual(saved.first, "e1")
    XCTAssertEqual(saved.last, "new")
  }

  /// There is no queue then. What is on the disk may be readable later.
  func testAFileThatCannotBeReadIsLeftAlone() async {
    h.disk[.eventQueue] = #"{"event_name":"old"}"# + "\n"
    h.disk.failReads(of: .eventQueue)
    await h.start()
    await startQueue()
    await add("lost")
    h.disk.failReads(of: .eventQueue, false)
    await add("lost too")
    let flush = h.call { await $0.flush() }
    await h.settle()
    XCTAssertTrue(flush.isDone)
    XCTAssertEqual(saved, ["old"])
    XCTAssertEqual(sender.names, [])

    // Deleting it still works, and then there is a queue again.
    await h.core { try? $0.queue.clear() }
    XCTAssertNil(h.disk[.eventQueue])
    await add("new")
    XCTAssertEqual(saved, ["new"])
  }

  /// As with the saved choice, a return to the app is when a new try can work.
  func testAFileThatCouldNotBeReadIsReadAgainAtAReturn() async {
    var config = Harness.config
    config.debugLogging = true
    h.disk[.eventQueue] = #"{"event_name":"old","customer_id":"c-secret"}"# + "\n"
    h.disk.failReads(of: .eventQueue)
    await h.start(config)
    await h.sceneActive()
    XCTAssertEqual(h.log.debugLines.count, 1)
    await h.becameActive()
    XCTAssertEqual(h.log.debugLines.count, 2, "still locked, and tried once more")
    XCTAssertFalse(h.log.debugLines.joined().contains("secret"))
    XCTAssertEqual(sender.names, [])

    h.disk.failReads(of: .eventQueue, false)
    await h.becameActive()
    XCTAssertEqual(sender.names, [["old"]])
    await add("new")
    XCTAssertEqual(saved, ["new"])
    h.disk.forgetOperations()
    await h.becameActive()
    XCTAssertEqual(h.disk.operations, [], "it is read once")
    XCTAssertEqual(saved, ["new"])
    XCTAssertEqual(sender.names, [["old"]], "a return alone sends nothing")
  }

  /// What a no could not delete is not for this process, although the file can be
  /// read.
  func testAReturnDoesNotBringBackWhatCouldNotBeCleared() async {
    sender.answers(.keep)
    for couldBeRead in [true, false] {
      h.disk[.eventQueue] = #"{"event_name":"old"}"# + "\n"
      h.disk.failReads(of: .eventQueue, !couldBeRead)
      await h.open()
      h.disk.failReads(of: .eventQueue, false)
      h.disk.failDeletes(of: .eventQueue)
      let before = sender.batches.count
      await h.core { try? $0.queue.clear() }
      await h.becameActive()
      await add("lost")
      XCTAssertEqual(sender.batches.count, before)
      XCTAssertEqual(saved, ["old"])
      h.disk.failDeletes(of: .eventQueue, false)
      await h.relaunch()
    }
  }

  func testAnEventThatCannotBeWrittenIsSentAllTheSame() async {
    await h.start()
    h.disk.failWrites(of: .eventQueue)
    await add("a")
    await startQueue()
    XCTAssertEqual(sender.names, [["a"]])
  }

  func testARepeatedIdentifyIsLeftOutOnRequest() async {
    await h.start()
    let user: JsonObject = ["type": .string("identify"), "customer_id": .string("c"), "name": .string("Ann")]
    var other = user
    other["email"] = .string("a@example.com")
    for (event, unlessRepeated, count) in [
      (user, true, 1), (user, true, 1), (user, false, 2), (other, true, 3), (user, true, 4),
    ] {
      await h.core { $0.queue.add(event, unlessRepeated: unlessRepeated) }
      // Another event in between does not matter.
      if count == 1 { await h.core { $0.queue.add(["type": .string("custom")]) } }
      let identifies = h.disk.events.filter { $0["type"] == .string("identify") }
      XCTAssertEqual(identifies.count, count)
    }
  }

  // MARK: - Sending

  func testABatchLeavesTheQueueWhenItIsAcceptedOrRefusedForGood() async {
    await h.start()
    for (outcome, left) in [(BatchOutcome.keep, ["x"]), (.accepted, []), (.refused, [])] {
      sender.answers(outcome)
      await add("x")
      await startQueue()
      XCTAssertEqual(saved, left, "\(outcome)")
      await h.core { try? $0.queue.clear() }
    }
  }

  func testABatchIsKeptForTheNextTimeAndSentUnchanged() async {
    sender.answers(.keep)
    await h.start()
    await add("a", "b")
    await startQueue()
    await h.advance(EventQueue.flushIntervalMs)
    XCTAssertEqual(sender.names, [["a", "b"], ["a", "b"]])
    XCTAssertEqual(sender.batches.first, sender.batches.last)
  }

  func testEventsGoOutEveryHalfMinute() async {
    await h.start()
    await startQueue()
    await add("a")
    await h.advance(29_999)
    XCTAssertEqual(sender.names, [])
    await h.advance(1)
    XCTAssertEqual(sender.names, [["a"]])
    await add("b")
    await h.advance(30_000)
    XCTAssertEqual(sender.names, [["a"], ["b"]])
  }

  func testTwentyEventsDoNotWaitForTheTimer() async {
    await h.start()
    await startQueue()
    for number in 1...19 { await add("e\(number)") }
    XCTAssertEqual(sender.batches.count, 0)
    await add("e20")
    XCTAssertEqual(sender.batches.map(\.count), [20])
  }

  /// Or a server that is down, or a sign-in page, would get a request for each event.
  func testAfterAKeptBatchNewEventsWaitForTheTimer() async {
    await h.start()
    await startQueue()
    sender.answers(.keep)
    for number in 1...60 { await add("e\(number)") }
    XCTAssertEqual(sender.batches.map(\.count), [20])
    await h.advance(EventQueue.flushIntervalMs)
    XCTAssertEqual(sender.batches.count, 2)
    await add("e61")
    XCTAssertEqual(sender.batches.count, 2, "that one was kept too")

    // The app's own call does not wait.
    sender.answers(.accepted)
    _ = h.call { await $0.flush() }
    await h.settle()
    XCTAssertEqual(sender.batches.map(\.count), [20, 60, 61])
    for number in 1...20 { await add("f\(number)") }
    XCTAssertEqual(sender.batches.map(\.count), [20, 60, 61, 20], "a success ends the wait")
  }

  func testAStartEndsTheWaitAfterAKeptBatch() async {
    for endsAfterTheStart in [false, true] {
      let sender = Sender()
      let h = Harness(wiring: sender.wiring)
      func add(_ count: Int) async {
        await h.core { core in
          for _ in 0..<count { core.queue.add(["type": .string("custom")]) }
        }
        await h.settle()
      }
      await h.start()
      await h.core { $0.queue.start() }
      sender.answers(.keep)
      let hold = sender.hold()
      await add(20)
      if !endsAfterTheStart { hold.release() }
      await h.settle()
      await h.core { core in
        core.queue.stop()
        try? core.queue.clear()
        core.queue.start()
      }
      hold.release()
      await h.settle()
      await add(20)
      XCTAssertEqual(sender.batches.map(\.count), [20, 20], "\(endsAfterTheStart)")
    }
  }

  func testABatchHasAHundredEventsAtMost() async {
    h.disk[.eventQueue] = (0..<150).map { #"{"event_name":"e\#($0)"}"# + "\n" }.joined()
    await h.start()
    await startQueue()
    XCTAssertEqual(sender.names, [(0..<100).map { "e\($0)" }])
    XCTAssertEqual(saved, (100..<150).map { "e\($0)" })
  }

  func testEventsOlderThanAWeekAreDropped() async {
    let now = h.time.wallMs()
    let week = EventQueue.maxAgeMs
    h.disk[.eventQueue] = [("old", now - week - 1), ("edge", now - week), ("new", now)].map {
      #"{"event_name":"\#($0.0)","client_timestamp":"\#(IsoTime.text(ms: $0.1))"}"# + "\n"
    }.joined()
    sender.answers(.keep)
    await h.start()
    await startQueue()
    XCTAssertEqual(sender.names, [["edge", "new"]])
    XCTAssertEqual(saved, ["edge", "new"])
  }

  func testASecondFlushJoinsTheOneOnItsWay() async {
    await h.start()
    await startQueue()
    let hold = sender.hold()
    await add("a")
    let first = h.call { await $0.flush() }
    await h.settle()
    let second = h.call { await $0.flush() }
    await h.settle()
    XCTAssertFalse(first.isDone)
    XCTAssertFalse(second.isDone)
    hold.release()
    await h.settle()
    XCTAssertTrue(first.isDone)
    XCTAssertTrue(second.isDone)
    XCTAssertEqual(sender.batches.count, 1)
  }

  func testAFlushWithNothingToSendReturnsAtOnce() async {
    await h.start()
    for isStarted in [false, true] {
      if isStarted { await startQueue() }
      let flush = h.call { await $0.flush() }
      await h.settle()
      XCTAssertTrue(flush.isDone)
    }
    XCTAssertEqual(sender.batches.count, 0)
  }

  /// A full queue drops part of the batch while it is on its way.
  func testOnlyTheSentEventsLeaveAFullQueue() async {
    h.disk[.eventQueue] = (0..<1_000).map { #"{"event_name":"e\#($0)"}"# + "\n" }.joined()
    let hold = sender.hold()
    await h.start()
    await startQueue()
    await add("new")
    hold.release()
    await h.settle()
    XCTAssertEqual(saved, (100..<1_000).map { "e\($0)" } + ["new"])
  }

  // MARK: - Clearing

  func testClearingDeletesTheFileUnread() async {
    h.disk[.eventQueue] = #"{"event_name":"old"}"# + "\n"
    await h.start()
    await h.core { try? $0.queue.clear() }
    XCTAssertNil(h.disk[.eventQueue])
    XCTAssertFalse(h.disk.operations.contains(.read(.eventQueue)))
    await startQueue()
    XCTAssertEqual(sender.names, [])
  }

  func testAClearedQueueDoesNotReadTheFileThatStayedThere() async {
    h.disk[.eventQueue] = #"{"event_name":"old"}"# + "\n"
    h.disk.failDeletes(of: .eventQueue)
    await h.start()
    let isCleared = await h.core { (try? $0.queue.clear()) != nil }
    XCTAssertFalse(isCleared)
    await startQueue()
    await add("lost")
    XCTAssertEqual(sender.names, [])
    XCTAssertEqual(saved, ["old"])
  }

  func testABatchOnItsWayDoesNotTouchTheQueueAfterAClear() async {
    await h.start()
    await add("old")
    let hold = sender.hold()
    await startQueue()
    await h.core { try? $0.queue.clear() }
    await add("new")
    hold.release()
    await h.settle()
    XCTAssertEqual(saved, ["new"])
  }

  /// A no deleted the file, and it stays deleted.
  func testTheAnswerToABatchFromBeforeAClearWritesNothing() async {
    await h.start()
    await add("old")
    let hold = sender.hold()
    await startQueue()
    await h.core { try? $0.queue.clear() }
    hold.release()
    await h.settle()
    XCTAssertNil(h.disk[.eventQueue])
  }

  /// The batch on its way was stopped, so the caller of a yes would wait half a
  /// minute for its events.
  func testAFlushFollowsTheOneThatAStopEnded() async throws {
    await h.start()
    await add("old")
    let hold = sender.hold()
    await startQueue()
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await add("new")
    await startQueue()
    let flush = h.call { await $0.flush() }
    await h.settle()
    XCTAssertEqual(sender.names, [["old"]])
    XCTAssertFalse(flush.isDone)
    hold.release()
    await h.settle()
    XCTAssertEqual(sender.names, [["old"], ["new"]])
    XCTAssertTrue(flush.isDone)
    XCTAssertEqual(saved, [])
  }

  /// Also for a part of the SDK that has work left from before the no.
  func testNothingIsQueuedAfterANo() async throws {
    await h.start()
    try await h.adto.setEnabled(false)
    await h.core { $0.record(["type": .string("custom"), "event_name": .string("late")]) }
    XCTAssertEqual(saved, [])
    try await h.adto.setEnabled(true)
    await h.core { $0.record(["type": .string("custom"), "event_name": .string("new")]) }
    XCTAssertEqual(saved, ["new"])
  }

  func testAStoppedQueueKeepsEventsAndSendsNone() async {
    await h.start()
    await startQueue()
    await h.core { $0.queue.stop() }
    await add("held")
    await h.advance(120_000)
    XCTAssertEqual(sender.names, [])
    XCTAssertEqual(h.time.timersMs, [])
    XCTAssertEqual(saved, ["held"])
  }
}
