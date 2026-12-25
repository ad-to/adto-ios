import UIKit
import XCTest

@testable import AdtoSDK
@testable import TestApp

/// What iOS tells the SDK about the screen.
final class SystemAppStartsTests: XCTestCase {
  /// At the start of the app itself, seen from the place where apps start the SDK.
  @MainActor
  func testIOSReportsTheFirstScreen() {
    XCTAssertEqual(Set(TestApp.reportsOfTheStart), ["scene", "app"], "\(TestApp.reportsOfTheStart)")
  }

  /// An app can start the SDK when its scene is active already, such as after a
  /// question about consent. No report comes then.
  func testALateStartFindsTheActiveScene() async throws {
    let h = Harness(wiring: .standIns)
    let adto = Adto(line: h.line, starts: SystemAppStarts())
    adto.initialize(Harness.config)
    for _ in 0..<100 {
      if await h.core({ $0.hasShownScreen }) { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    let hasShownScreen = await h.core { $0.hasShownScreen }
    XCTAssertTrue(hasShownScreen)
  }

  /// All of this happens before the main thread gets to look for a scene.
  @MainActor
  func testBothReportsReachTheLineAtOnce() {
    let h = Harness(wiring: .standIns)
    h.adto.initialize(Harness.config)
    h.jobs.pause()
    while h.jobs.step() {}
    SystemAppStarts().observe(h.line)
    XCTAssertFalse(h.jobs.step(), "nothing is looked up in place")
    for name in [UIScene.didActivateNotification, UIApplication.didBecomeActiveNotification] {
      NotificationCenter.default.post(name: name, object: nil)
      XCTAssertTrue(h.jobs.step(), name.rawValue)
      while h.jobs.step() {}
    }
    NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    XCTAssertFalse(h.jobs.step())
    h.jobs.resume()
  }
}
