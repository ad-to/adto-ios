import Foundation
import XCTest

@testable import AdtoSDK

/// Answers about collection, links and returns to the app in every order. A call
/// is one step on the line, so what can differ is where a second call gets in
/// between the steps of the work that the first one started. Each test tries all
/// of these places, or lets each file operation fail once.
final class ConsentOrderTests: XCTestCase {
  private static let leftover = #"{"type":"custom","event_name":"old_event","client_event_id":"old-1"}"# + "\n"

  private static func saved(_ enabled: Bool) -> String {
    #"{"enabled":\#(enabled),"customer_id":"old-customer","install_id":"kept"}"#
  }

  /// One launch, and one place at which the second call comes.
  private final class Run {
    let h = Harness(wiring: .standIns)
    let steps: Int
    /// The answers to `give`, nil for one without an error.
    let answers = Locked([String?]())
    let isPastTheEnd = Locked(false)
    /// Whether the second call came after what it races had taken effect.
    let isLate = Locked(Bool?.none)
    /// How many requests had left when the last no took effect.
    let requestsAtTheNo = Locked(0)

    init(steps: Int = 0) { self.steps = steps }

    /// Starts `first`, lets the line and the jobs take some steps, and then calls
    /// `second`. With -1 steps `second` comes before `first`.
    func race(_ first: () -> Void, _ second: () -> Void) async {
      h.jobs.pause()
      if steps < 0 { second() }
      first()
      guard steps >= 0 else {
        h.jobs.resume()
        return await h.settle()
      }
      for _ in 0..<steps where !h.jobs.step() { isPastTheEnd.withLock { $0 = true } }
      second()
      h.jobs.resume()
      await h.settle()
    }

    /// `setEnabled` without waiting for the answer.
    func give(_ enabled: Bool) {
      h.line.post { [answers, requestsAtTheNo, server = h.server] line in
        let result = line.core.setEnabled(enabled)
        if !enabled { requestsAtTheNo.withLock { $0 = server.requests.count } }
        answers.withLock {
          if case .failure(let error) = result { $0.append(error.message) } else { $0.append(nil) }
        }
      }
    }

    func note(_ isLate: @escaping @Sendable (Core) -> Bool) {
      h.line.post { [side = self.isLate] line in
        let late = isLate(line.core)
        side.withLock { $0 = late }
      }
    }

    func answer(_ enabled: Bool) async -> String? {
      give(enabled)
      await h.settle()
      return answers.withLock { $0.removeLast() }
    }

    func track(_ name: String) async {
      h.adto.trackEvent(name)
      await h.settle()
      for _ in 0..<2 {
        _ = h.call { await $0.flush() }
        await h.settle()
      }
    }

    var sent: String { text(h.server.requests) }
    var sentAfterTheNo: String { text(h.server.requests.dropFirst(requestsAtTheNo.withLock { $0 })) }
    private func text(_ requests: some Sequence<FakeServer.Request>) -> String {
      requests.map { $0.body?.text ?? "" }.joined()
    }
    func isEnabled() async -> Bool { await h.core { $0.isEnabled } }
    func isReported(_ slug: String) -> Bool {
      h.server.requests(to: "/api/v1/app-opens").contains { $0.body == .object(["slug": .string(slug)]) }
    }
  }

  /// Runs the test at every place, until the work is over before the place is
  /// reached. The places must fall on both sides of the race, unless the order of
  /// the calls is given.
  private func sweep(
    inOrder: Bool = false, _ scenario: (Run) async throws -> Void, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    var sides: Set<Bool?> = []
    for steps in (inOrder ? 0 : -1)..<200 {
      let run = Run(steps: steps)
      let failures = testRun?.failureCount ?? 0
      try await scenario(run)
      if testRun?.failureCount != failures { return XCTFail("after \(steps) steps", file: file, line: line) }
      sides.insert(run.isLate.withLock { $0 })
      if run.isPastTheEnd.withLock({ $0 }) {
        if !inOrder { XCTAssertEqual(sides, [false, true], file: file, line: line) }
        XCTAssertGreaterThan(steps, 3, file: file, line: line)
        return
      }
    }
    XCTFail("the work never ended", file: file, line: line)
  }

  private func startLocked(_ run: Run, _ saved: String) async {
    run.h.disk[.sdkState] = saved
    run.h.disk[.eventQueue] = Self.leftover
    run.h.disk.failReads(of: .sdkState)
    await run.h.open()
    run.h.disk.failReads(of: .sdkState, false)
  }

  // MARK: - During a return to the app that reads the choice

  func testAYesWhileTheReturnFindsANo() async throws {
    for (clearFails, isLoggedOut) in [(false, false), (false, true), (true, false), (true, true)] {
      try await sweep { run in
        await startLocked(run, Self.saved(false))
        if isLoggedOut { run.h.disk[.logout] = "{}" }
        run.h.disk.failDeletes(of: .eventQueue, clearFails)
        await run.race {
          run.h.starts.becameActive()
        } _: {
          run.note { !$0.state.isUnreadable }
          run.give(true)
        }
        if clearFails {
          XCTAssertNotNil(run.answers.withLock { $0 }.last ?? nil)
          var error = await run.answer(true)
          XCTAssertNotNil(error)
          let isOff = await run.isEnabled()
          XCTAssertFalse(isOff)
          await run.track("while_off")
          XCTAssertEqual(run.h.server.lines, [])
          run.h.disk.failDeletes(of: .eventQueue, false)
          let isUnreadable = await run.h.core { $0.state.isUnreadable }
          if !isUnreadable {
            // The return found the no and could not clean up. Only a no does.
            error = await run.answer(true)
            XCTAssertNotNil(error)
            error = await run.answer(false)
            XCTAssertNil(error)
          }
          error = await run.answer(true)
          XCTAssertNil(error)
        } else {
          XCTAssertEqual(run.answers.withLock { $0 }, [nil])
        }
        let isOn = await run.isEnabled()
        XCTAssertTrue(isOn)
        await run.track("new_event")
        XCTAssertTrue(run.sent.contains("new_event"))
        for old in ["old_event", "old-customer", "while_off"] { XCTAssertFalse(run.sent.contains(old), old) }
      }
    }
  }

  func testANoThatCannotBeSavedWhileTheReturnFindsAYes() async throws {
    for isLoggedOut in [false, true] {
      try await sweep { run in
        await startLocked(run, Self.saved(true))
        if isLoggedOut { run.h.disk[.logout] = "{}" }
        await run.race {
          run.h.starts.becameActive()
        } _: {
          run.note { !$0.state.isUnreadable }
          run.h.line.post { [disk = run.h.disk] _ in disk.failWrites(of: .sdkState) }
          run.give(false)
          run.give(true)
        }
        XCTAssertEqual(run.answers.withLock { $0 }.map { $0 != nil }, [true, true])
        XCTAssertEqual(run.sentAfterTheNo, "")
        let isOff = await run.isEnabled()
        XCTAssertFalse(isOff)
        await run.track("while_off")
        run.h.disk.failWrites(of: .sdkState, false)
        var error = await run.answer(true)
        XCTAssertNotNil(error, "the no has to be saved first")
        error = await run.answer(false)
        XCTAssertNil(error)
        error = await run.answer(true)
        XCTAssertNil(error)
        await run.track("new_event")
        XCTAssertTrue(run.sent.contains("new_event"))
        XCTAssertFalse(run.sent.contains("while_off"))
        XCTAssertFalse(run.sentAfterTheNo.contains("old_event"))
      }
    }
  }

  func testALinkWhileTheReturnFindsAYes() async throws {
    try await sweep { run in
      let clicks = Locked([String]())
      let stream = run.h.adto.linkClicks
      run.h.jobs.start { for await click in stream { clicks.withLock { $0.append(click.slug) } } }
      await startLocked(run, Self.saved(true))
      run.h.adto.receive(URL(string: "https://demo.adto.app/early")!)
      await run.h.settle()
      await run.race {
        run.h.starts.becameActive()
      } _: {
        run.note { !$0.state.isUnreadable }
        run.h.adto.receive(URL(string: "https://demo.adto.app/summer")!)
      }
      await run.track("new_event")
      XCTAssertEqual(clicks.withLock { $0 }, ["early", "summer"])
      XCTAssertFalse(run.isReported("early"))
      XCTAssertEqual(run.isReported("summer"), run.isLate.withLock { $0 })
      XCTAssertTrue(run.sent.contains("old_event"))
      XCTAssertTrue(run.sent.contains("new_event"))
    }
  }

  func testASecondReturnAfterOneThatCouldNotRead() async throws {
    for enabled in [true, false] {
      try await sweep { run in
        await startLocked(run, Self.saved(enabled))
        run.h.disk.failReads(of: .sdkState)
        run.h.disk.forgetOperations()
        await run.race {
          run.h.starts.becameActive()
        } _: {
          run.note { [disk = run.h.disk] _ in disk.operations.contains(.read(.sdkState)) }
          run.h.line.post { [disk = run.h.disk] _ in disk.failReads(of: .sdkState, false) }
          run.h.starts.becameActive()
        }
        let isOn = await run.isEnabled()
        XCTAssertEqual(isOn, enabled)
        if !enabled {
          await run.track("while_off")
          XCTAssertEqual(run.h.server.lines, [])
          let error = await run.answer(true)
          XCTAssertNil(error)
        }
        await run.track("new_event")
        XCTAssertTrue(run.sent.contains("new_event"))
        XCTAssertFalse(run.sent.contains("while_off"))
        XCTAssertEqual(run.sent.contains("old_event"), enabled)
      }
    }
  }

  // MARK: - During a yes

  func testALinkWhileAYesClears() async throws {
    try await sweep { run in
      run.h.disk[.sdkState] = ""
      run.h.disk[.eventQueue] = Self.leftover
      await run.h.open()
      let isOnAtArrival = Locked(false)
      await run.race {
        run.give(true)
      } _: {
        run.note { core in
          isOnAtArrival.withLock { $0 = core.isEnabled }
          return core.isEnabled
        }
        run.h.adto.receive(URL(string: "https://demo.adto.app/summer")!)
      }
      XCTAssertEqual(run.answers.withLock { $0 }, [nil])
      await run.track("new_event")
      XCTAssertFalse(run.sent.contains("old_event"))
      XCTAssertEqual(run.isReported("summer"), isOnAtArrival.withLock { $0 })
    }
  }

  /// The yes waits for the settings, starts the install and then the events. A no
  /// at any point of that ends it.
  func testANoAtEveryPointOfAYes() async throws {
    try await sweep { run in
      await run.h.open(enabled: false)
      run.h.adto.trackEvent("before")
      await run.h.settle()
      await run.race {
        run.give(true)
      } _: {
        run.note { $0.isEnabled }
        run.give(false)
      }
      let isYesLast = run.steps < 0
      if !isYesLast {
        await run.h.advance(120_000)
        XCTAssertEqual(run.h.server.requests.count, run.requestsAtTheNo.withLock { $0 }, "\(run.h.server.lines)")
        XCTAssertEqual(run.h.disk.events, [])
      }
      let isOn = await run.isEnabled()
      XCTAssertEqual(isOn, isYesLast)
    }
  }

  // MARK: - Several answers

  /// No answer is overtaken, whatever the ones before it still have to do, and
  /// although the first write fails.
  func testThreeAnswers() async throws {
    for (answers, first) in [
      ([false, false, true], 1), ([false, false, true], 2), ([false, true, false], 1), ([false, true, false], 2),
    ] {
      try await sweep(inOrder: true) { run in
        await run.h.open(enabled: false)
        run.h.adto.receive(URL(string: "https://demo.adto.app/early")!)
        run.h.adto.trackEvent("before")
        await run.h.settle()
        run.h.disk.forgetOperations()
        run.h.disk.fail(operation: 1)
        await run.race {
          for answer in answers.prefix(first) { run.give(answer) }
          // An event of the app as soon as a yes counts.
          if answers[first - 1] { run.h.adto.trackEvent("after_yes") }
        } _: {
          for answer in answers.dropFirst(first) { run.give(answer) }
          if answers[2] { run.h.adto.trackEvent("after_yes") }
        }
        XCTAssertEqual(run.answers.withLock { $0 }, [nil, nil, nil])
        let isOn = await run.isEnabled()
        XCTAssertEqual(isOn, answers[2])
        XCTAssertEqual(run.h.disk[.sdkState]?.contains("\"enabled\":\(answers[2])"), true)
        if !answers[2] {
          let count = run.h.server.requests.count
          await run.track("while_off")
          XCTAssertEqual(run.h.server.requests.count, count)
          let error = await run.answer(true)
          XCTAssertNil(error)
        }
        await run.track("new_event")
        XCTAssertTrue(run.sent.contains("new_event"))
        if answers[2] { XCTAssertTrue(run.sent.contains("after_yes")) }
        XCTAssertFalse(run.sent.contains("\"before\""))
        XCTAssertFalse(run.sent.contains("while_off"))
        XCTAssertFalse(run.isReported("early"))
      }
    }
  }

  // MARK: - Every file operation that fails

  private enum Step: Equatable { case yes, no, comeBack }

  /// What must hold whatever fails: an answer without an error counts, after one
  /// with an error collection is off, and nothing from before the no is sent, now
  /// or after the next start.
  func testEveryFileOperationThatFails() async {
    let scenarios: [(isLocked: Bool, saved: Bool?, steps: [Step])] = [
      (false, nil, [.no]), (false, nil, [.no, .yes]), (false, nil, [.no, .no, .yes]), (false, nil, [.no, .yes, .no]),
      (false, true, [.no]), (false, true, [.no, .yes]),
      (true, false, [.yes]), (true, false, [.comeBack, .yes]), (true, false, [.no, .yes]),
      (true, true, [.comeBack, .no]), (true, true, [.no, .comeBack]), (true, true, [.yes, .comeBack]),
    ]
    for scenario in scenarios {
      for howMany in 1...3 {
        for first in 1...30 {
          let run = Run()
          if let saved = scenario.saved { run.h.disk[.sdkState] = Self.saved(saved) }
          run.h.disk[.eventQueue] = Self.leftover
          if scenario.isLocked { run.h.disk.failReads(of: .sdkState) }
          await run.h.start(enabled: scenario.saved != nil)
          await run.h.sceneActive()
          run.h.disk.failReads(of: .sdkState, false)
          await run.h.settle()
          run.requestsAtTheNo.withLock { $0 = run.h.server.requests.count }
          run.h.disk.forgetOperations()
          for number in first..<(first + howMany) { run.h.disk.fail(operation: number) }

          let place = "\(scenario) \(howMany) failing from operation \(first)"
          for step in scenario.steps {
            if step == .comeBack {
              await run.h.becameActive()
              continue
            }
            let error = await run.answer(step == .yes)
            let isOn = await run.isEnabled()
            XCTAssertEqual(isOn, step == .yes && error == nil, place)
            if step == .no, error == nil { XCTAssertTrue(hasSavedNo(run), place) }
          }
          let isDone = run.h.disk.operations.count < first
          await run.h.advance(60_000)
          if scenario.steps.contains(.no) || scenario.saved == false {
            XCTAssertFalse(run.sentAfterTheNo.contains("old_event"), place)
          }

          // The next start.
          let isNo = hasSavedNo(run)
          await run.h.relaunch()
          await run.h.open()
          await run.h.advance(60_000)
          if isNo { XCTAssertEqual(run.h.server.lines, [], place) }
          // With three the note about the customer can't be written either.
          if scenario.steps.last == .no, howMany < 3 {
            await run.track("next")
            XCTAssertFalse(run.sent.contains("old-customer"), place)
          }
          if isDone { break }
          XCTAssertLessThan(first, 30, "the operations must end")
        }
      }
    }
  }

  private func hasSavedNo(_ run: Run) -> Bool {
    run.h.disk[.sdkState]?.contains(#""enabled":false"#) == true
  }
}
