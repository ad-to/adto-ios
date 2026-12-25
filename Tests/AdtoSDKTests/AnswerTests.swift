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

  func testABlockingReadRunsOffTheMainThread() async {
    let wasMain = await offMain { Thread.isMainThread }
    XCTAssertEqual(wasMain, false)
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
