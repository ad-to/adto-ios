import Foundation
import XCTest

@testable import AdtoSDK

/// The tests of everything else trust `settle`, `advance` and the fakes. Here
/// they are tested themselves.
final class HarnessTests: XCTestCase {
  private static let request = HttpRequest(
    method: "POST", url: "https://api.adto.app/api/v1/events", headers: [("X-One", "1")], body: Data(#"{"a":1}"#.utf8),
    timeoutMs: 10_000)

  /// A job of the SDK that sends, waits for a timer and comes back to the line.
  private func startJob(_ h: Harness, _ log: SlotLog) {
    h.line.post { line in
      line.core.start { line in
        log.add("started")
        let response = try? await line.seams.transport.send(Self.request, permit: nil)
        await line.run { _ in log.add("answer \(response?.status ?? 0)") }
        await firstAnswer { answer in _ = line.seams.scheduler.after(500) { answer.give(()) } }
        await line.run { _ in log.add("timer") }
      }
    }
  }

  func testSettleEndsWithARequestHeldAndATimerWaiting() async {
    let h = Harness()
    let log = SlotLog()
    let answers = h.server.holdAnswers(to: "/api/v1/events")
    startJob(h, log)

    await h.settle()
    XCTAssertEqual(log.entries, ["started"])
    XCTAssertEqual(h.server.lines, ["POST /api/v1/events"])
    XCTAssertEqual(h.time.timersMs, [10_000], "the time limit of the request")

    answers.release()
    await h.settle()
    XCTAssertEqual(log.entries, ["started", "answer 200"])
    XCTAssertEqual(h.time.timersMs, [500])

    await h.advance(499)
    XCTAssertEqual(log.entries.last, "answer 200")
    await h.advance(1)
    XCTAssertEqual(log.entries.last, "timer")
    XCTAssertEqual(h.time.timersMs, [])
  }

  /// Child tasks, groups, other actors and many steps in a row: `settle` returns
  /// only when all of them have come to rest.
  func testSettleWaitsForEverythingThatCanGoOn() async {
    actor Counter {
      var count = 0
      func add() { count += 1 }
    }
    for _ in 0..<50 {
      let h = Harness()
      let counter = Counter()
      let done = Locked(0)
      for _ in 0..<5 {
        h.line.post { line in
          line.core.start { line in
            await withTaskGroup(of: Void.self) { group in
              for _ in 0..<10 {
                group.addTask {
                  await counter.add()
                  await Task.yield()
                  await line.run { _ in done.withLock { $0 += 1 } }
                }
              }
            }
            async let last: Void = counter.add()
            await last
          }
        }
      }
      await h.settle()
      XCTAssertEqual(done.withLock { $0 }, 50)
      let count = await counter.count
      XCTAssertEqual(count, 55)
    }
  }

  func testARequestThatTakesTooLongFails() async {
    let h = Harness()
    let log = SlotLog()
    _ = h.server.holdAnswers(to: "/api/v1/events")
    startJob(h, log)
    await h.advance(9_999)
    XCTAssertEqual(log.entries, ["started"])
    await h.advance(1)
    XCTAssertEqual(log.entries, ["started", "answer 0"])
  }

  func testTheServerSeesWhatWasSentAndTellsItsTime() async throws {
    let h = Harness()
    h.server.aheadMs = 3_600_000
    let got = h.call { [transport = h.line.seams.transport] _ in try await transport.send(Self.request, permit: nil) }
    await h.settle()
    let response = try await got.value()
    XCTAssertEqual(response?.headers["date"], "Fri, 25 Dec 2026 13:00:00 GMT")
    XCTAssertEqual(h.server.requests.first?.body, .object(["a": .int(1)]))
    XCTAssertEqual(h.server.requests.first?.headers, ["x-one": "1"])
  }

  func testAnswersByPath() async throws {
    let h = Harness()
    h.server.reply(to: "/api/v1/resolve/*/*", .error(404, "not_found"), .json("{}"))
    var statuses: [Int?] = []
    for _ in 0..<3 {
      var request = Self.request
      request.url = "https://api.adto.app/api/v1/resolve/bob/launch"
      let call = h.call { [request, transport = h.line.seams.transport] _ in
        try await transport.send(request, permit: nil)
      }
      await h.settle()
      statuses.append(try await call.value()?.status)
    }
    XCTAssertEqual(statuses, [404, 200, 200])
  }

  /// After the app was closed its timers, answers and writes come to nothing.
  func testAClosedAppDoesNothingAnyMore() async {
    let h = Harness()
    let log = SlotLog()
    let answers = h.server.holdAnswers(to: "/api/v1/events")
    startJob(h, log)
    let files = h.line.seams.files
    h.line.post { line in _ = line.core.after(1_000) { _ in log.add("late") } }
    await h.settle()
    h.disk[.sdkState] = "0"

    await h.relaunch()
    answers.release()
    await h.advance(20_000)
    XCTAssertEqual(log.entries, ["started", "answer 0"])
    XCTAssertThrowsError(try files.write(Data("1".utf8), to: .sdkState))
    XCTAssertEqual(h.disk[.sdkState], "0")
    XCTAssertNoThrow(try h.line.seams.files.write(Data("1".utf8), to: .sdkState))
    XCTAssertEqual(h.disk[.sdkState], "1")
  }

  func testTimeStandsStillUntilTheTestMovesIt() async {
    let h = Harness()
    let log = SlotLog()
    h.line.post { line in
      _ = line.core.after(200) { _ in log.add("200") }
      _ = line.core.after(100) { line in
        log.add("100")
        _ = line.core.after(50) { _ in log.add("150") }
      }
      _ = line.core.after(100) { _ in log.add("100, set later") }
    }
    let start = h.time.wallMs()
    await h.advance(1_000)
    XCTAssertEqual(log.entries, ["100", "100, set later", "150", "200"])
    XCTAssertEqual(h.time.wallMs() - start, 1_000)
    XCTAssertEqual(IsoTime.text(ms: start), "2026-12-25T12:00:00.000Z")
  }

  func testTheDiskFailsWhenToldTo() throws {
    let disk = FakeDisk()
    try disk.write(Data("a".utf8), to: .sdkState)
    disk.failReads(of: .sdkState)
    XCTAssertThrowsError(try disk.read(.sdkState))
    disk.failWrites(of: .sdkState)
    XCTAssertThrowsError(try disk.write(Data("b".utf8), to: .sdkState))
    XCTAssertEqual(disk[.sdkState], "a")
    disk.failReads(of: .sdkState, false)
    XCTAssertEqual(try disk.read(.sdkState), Data("a".utf8))
    disk.forgetOperations()
    disk.fail(operation: 2)
    XCTAssertNoThrow(try disk.read(.sdkState))
    XCTAssertThrowsError(try disk.delete(.sdkState))
    XCTAssertEqual(disk.operations, [.read(.sdkState), .delete(.sdkState)])
  }
}
