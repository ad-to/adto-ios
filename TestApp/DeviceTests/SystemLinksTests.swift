import UIKit
import XCTest

@testable import AdtoSDK
@testable import TestApp

/// Links as iOS hands them to the app.
final class SystemLinksTests: XCTestCase {
  /// The test app passes on what its scene and SwiftUI get, as an app with both can.
  /// However many of them iOS tells, it is one tap.
  @MainActor
  func testALinkThatIOSOpensComesOnce() async throws {
    let clicks = Locked([AdtoLinkClick]())
    let listener = Task { for await click in Adto.shared.linkClicks { clicks.withLock { $0.append(click) } } }
    defer { listener.cancel() }
    // A new address each time: the same one within ten seconds is a repeat.
    let slug = "s\(Int.random(in: 1...1_000_000))"
    let url = try XCTUnwrap(URL(string: "adto-testapp://products/42?adto_l=demo/\(slug)"))
    let isOpened = await UIApplication.shared.open(url)
    XCTAssertTrue(isOpened)
    for _ in 0..<250 where clicks.withLock({ $0.isEmpty }) { try await Task.sleep(nanoseconds: 20_000_000) }
    try await Task.sleep(nanoseconds: 500_000_000)
    let got = clicks.withLock { $0 }
    XCTAssertEqual(got.map(\.slug), [slug])
    XCTAssertEqual(got.first?.username, "demo")
    XCTAssertEqual(got.first?.originalUrl, url.absoluteString)
  }

  @MainActor
  func testAUniversalLinkIsTakenFromItsActivity() async {
    let h = Harness(wiring: .standIns)
    let listener = LinkListener(h)
    await h.open(link: nil)
    let link = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
    link.webpageURL = Harness.link("spring")
    h.adto.receive(link)
    let other = NSUserActivity(activityType: "app.adto.other")
    other.webpageURL = Harness.link("summer")
    h.adto.receive(other)
    h.adto.receive(NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb))
    await h.settle()
    XCTAssertEqual(listener.slugs, ["spring"])
  }
}
