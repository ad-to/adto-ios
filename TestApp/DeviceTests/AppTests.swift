import XCTest

@testable import AdtoSDK
@testable import TestApp

/// The SDK as an app uses it: `Adto.shared` with everything real.
final class AppTests: XCTestCase {
  /// The app starts it in `App.init()`, before UIKit, and once more in its app
  /// delegate.
  @MainActor
  func testTheAppHasStartedTheSDKTwiceAndTheSecondOneWasIgnored() async {
    let diagnostics = await Adto.shared.diagnostics()
    XCTAssertEqual(diagnostics.startErrors.count, 1, "\(diagnostics.startErrors)")
    XCTAssertEqual(diagnostics.startErrors.first?.contains("second call"), true)
    XCTAssertTrue(SceneDelegate.hasConnected)
  }

  /// No crash, and every call comes back.
  @MainActor
  func testEveryCall() async {
    let errors = await EveryCall.run()
    XCTAssertEqual(
      Set(errors.keys),
      ["createLink", "createReferralLink", "createReferralLink with a campaign", "resolveLink"], "\(errors)")
    let isEnabled = await Adto.shared.isEnabled()
    XCTAssertFalse(isEnabled)
  }

  func testTheRealTimer() async {
    let began = SystemClock().monoMs()
    await firstAnswer { answer in _ = SystemScheduler().after(50) { answer.give(()) } }
    XCTAssertGreaterThanOrEqual(SystemClock().monoMs() - began, 50)

    let hasFired = Locked(false)
    let timer = SystemScheduler().after(50) { hasFired.withLock { $0 = true } }
    timer.cancel()
    await firstAnswer { answer in _ = SystemScheduler().after(150) { answer.give(()) } }
    XCTAssertFalse(hasFired.withLock { $0 })
  }

  func testTheRealClocks() {
    let clock = SystemClock()
    XCTAssertEqual(Double(clock.wallMs()), Date().timeIntervalSince1970 * 1000, accuracy: 1_000)
    XCTAssertEqual(clock.utcOffsetMin(), TimeZone.current.secondsFromGMT() / 60)
    XCTAssertGreaterThan(clock.monoMs(), 0)
  }
}
