import Foundation
import XCTest

@testable import AdtoSDK

final class AnswerTests: XCTestCase {
  func testTheFirstAnswerCounts() async {
    let value = await firstAnswer { (answer: Answer<Int>) in
      answer.give(1)
      answer.give(2)
    }
    XCTAssertEqual(value, 1)
  }

  func testOnlyTheFirstAnswerIsToldThatItCounts() async {
    let early = Answer<Int>()
    XCTAssertTrue(early.give(nil))
    XCTAssertFalse(early.give(1))
    // The same when somebody waits already.
    let results = Locked([Bool]())
    let value = await firstAnswer { (answer: Answer<Int>) in
      results.withLock { $0 = [answer.give(1), answer.give(nil)] }
    }
    XCTAssertEqual(value, 1)
    XCTAssertEqual(results.withLock { $0 }, [true, false])
  }

  func testABlockingReadRunsOffTheMainThread() async {
    let wasMain = await offMain { Thread.isMainThread }
    XCTAssertEqual(wasMain, false)
  }

  func testReadsOnOneSerialQueueDoNotRunSideBySide() async {
    let queue = DispatchQueue(label: "test")
    let running = Locked(0)
    let most = Locked(0)
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<8 {
        group.addTask {
          _ = await offMain(on: queue) { () -> Bool? in
            let now = running.withLock {
              $0 += 1
              return $0
            }
            most.withLock { $0 = max($0, now) }
            usleep(2_000)
            running.withLock { $0 -= 1 }
            return true
          }
        }
      }
    }
    XCTAssertEqual(most.withLock { $0 }, 1)
  }

  @MainActor
  func testAMainThreadReadRunsOnIt() async {
    let wasMain = await onMain { Thread.isMainThread }
    XCTAssertEqual(wasMain, true)
  }

  /// The paste question can stay open for minutes. Without this, a time limit
  /// around the read would wait for the user too.
  func testACancelledReadAnswersWhileItsThreadStillWaits() async {
    let userAnswers = DispatchSemaphore(value: 0)
    let asked = expectation(description: "the read has started")
    let task = Task {
      await offMain { () -> String? in
        asked.fulfill()
        userAnswers.wait()
        return "too late"
      }
    }
    await fulfillment(of: [asked], timeout: 5)
    task.cancel()
    let value = await task.value
    XCTAssertNil(value)
    userAnswers.signal()
  }

  /// Else the user would see the paste question for a read nobody waits for.
  func testAReadThatWasCancelledBeforeNeverStarts() async {
    let started = Locked(false)
    let value = await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await offMain { () -> Int? in
        started.withLock { $0 = true }
        return 1
      }
    }.value
    XCTAssertNil(value)
    // One more trip through the same queue.
    _ = await offMain { true }
    XCTAssertFalse(started.withLock { $0 })
  }
}
