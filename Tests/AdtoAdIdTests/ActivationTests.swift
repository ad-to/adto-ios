import Foundation
import XCTest

@testable import AdtoAdId

/// The wait for an active app, with an app that the test controls.
@MainActor
final class ActivationTests: XCTestCase {
  private static let becameActive = Notification.Name("becameActive")

  private let center = NotificationCenter()
  private var isActive = false
  /// How often the wait has looked at the app.
  private var looks = 0
  private var hasEnded = false

  private func wait() -> Task<Void, Never> {
    Task {
      await waitUntilActive(Self.becameActive, in: center) {
        looks += 1
        return isActive
      }
      hasEnded = true
    }
  }

  private func hasLooked(_ times: Int) async -> Bool {
    await becomesTrue { looks >= times || hasEnded }
  }

  func testAnActiveAppNeedsNoReport() async {
    isActive = true
    let wait = wait()
    let hasEnded = await becomesTrue { self.hasEnded }
    XCTAssertTrue(hasEnded)
    wait.cancel()
  }

  func testAReportEndsTheWaitOnlyWhenTheAppIsActive() async {
    let wait = wait()
    _ = await hasLooked(1)
    XCTAssertFalse(hasEnded)

    center.post(name: Self.becameActive, object: nil)
    _ = await hasLooked(2)
    XCTAssertEqual(looks, 2)
    for _ in 0..<100 { await Task.yield() }
    XCTAssertFalse(hasEnded, "it is inactive again")

    isActive = true
    for _ in 0..<100 { await Task.yield() }
    XCTAssertFalse(hasEnded, "nothing was reported")
    center.post(name: Self.becameActive, object: nil)
    let hasEnded = await becomesTrue { self.hasEnded }
    XCTAssertTrue(hasEnded)
    wait.cancel()
  }

  func testCancellingEndsTheWait() async {
    let wait = wait()
    _ = await hasLooked(1)
    XCTAssertFalse(hasEnded)
    wait.cancel()
    let hasEnded = await becomesTrue { self.hasEnded }
    XCTAssertTrue(hasEnded)
    XCTAssertFalse(isActive)
  }
}
