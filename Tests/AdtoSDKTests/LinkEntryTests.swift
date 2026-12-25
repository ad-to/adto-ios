import Foundation
import XCTest

@testable import AdtoSDK

/// Links before the first screen, and which of them started the app.
final class LinkEntryTests: XCTestCase {
  private var h: Harness!

  override func setUp() {
    h = Harness(wiring: .standIns)
  }

  // MARK: - Before links are worked on

  func testLinksWaitForTheScreenAndTheSettings() async {
    let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
    let listener = LinkListener(h)
    await h.start()
    await h.receive("spring")
    let arrivedAtMs = h.time.wallMs()
    await h.advance(5_000)
    XCTAssertEqual(listener.slugs, [])
    await h.sceneActive()
    await h.receive("summer")
    XCTAssertEqual(listener.slugs, [])
    XCTAssertEqual(h.server.lines, ["GET /api/v1/sdk-config"])
    settings.release()
    await h.settle()
    XCTAssertEqual(listener.slugs, ["spring", "summer"])
    XCTAssertEqual(h.reported("clicks"), ["spring", "summer"])
    XCTAssertEqual(listener.clicks.first.map { IsoTime.ms($0.receivedAt) }, arrivedAtMs, "when it came")
  }

  func testAStartInTheBackgroundReportsNoLink() async throws {
    for choice in ["on", "waiting", "no"] {
      h = Harness(wiring: .standIns)
      let listener = LinkListener(h)
      await h.start(enabled: choice != "waiting")
      h.connect("spring")
      let inApp = h.handleUrl("summer")
      if choice == "no" { try await h.adto.setEnabled(false) }
      await h.advance(120_000)
      XCTAssertEqual(h.server.lines, [], choice)
      XCTAssertEqual(listener.slugs, [], choice)
      XCTAssertFalse(inApp.isDone, choice)
      await h.sceneActive()
      XCTAssertEqual(listener.slugs, ["spring", "summer"], choice)
      XCTAssertTrue(inApp.isDone, choice)
    }
  }

  /// A process that never shows a screen must not collect links without end.
  func testTheFiftyNewestLinksWaitForTheScreen() async throws {
    let listener = LinkListener(h)
    await h.start()
    let initial = h.initialLink()
    await h.receive("launch")
    let inApp = h.handleUrl("inapp")
    await h.settle()
    for number in 1...48 { await h.receive("link\(number)") }
    XCTAssertFalse(initial.isDone)
    await h.receive("link49")
    XCTAssertTrue(initial.isDone, "it is not known any more")
    XCTAssertFalse(inApp.isDone)
    await h.receive("link50")
    XCTAssertTrue(inApp.isDone)
    let answers = [try await initial.value(), try await inApp.value()]
    XCTAssertEqual(answers, [nil, nil])
    await h.sceneActive()
    XCTAssertEqual(listener.slugs, (1...50).map { "link\($0)" })
  }

  /// A no counts for the links that came before it, and the app gets them.
  func testANoAndAYesWhileLinksWait() async throws {
    let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
    let listener = LinkListener(h)
    await h.open(link: "spring")
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await h.receive("summer")
    settings.release()
    await h.advance(10_000)
    XCTAssertEqual(listener.slugs, ["spring", "summer"])
    XCTAssertEqual(h.reported("clicks"), ["summer"])
  }

  /// The same before the screen, where all of it waits.
  func testANoAndAYesBeforeTheScreen() async throws {
    let listener = LinkListener(h)
    await h.start()
    h.connect("spring")
    try await h.adto.setEnabled(false)
    h.adto.receive(Harness.link("summer"))
    try await h.adto.setEnabled(true)
    h.adto.receive(Harness.link("autumn"))
    await h.sceneActive()
    XCTAssertEqual(listener.slugs, ["spring", "summer", "autumn"])
    XCTAssertEqual(h.reported("clicks"), ["autumn"])
    XCTAssertEqual(h.reported("app-opens"), ["autumn"])
  }

  func testWithCollectionOffTheAppGetsItsLinks() async throws {
    h.disk[.sdkState] = #"{"enabled":false}"#
    let listener = LinkListener(h)
    await h.open(link: "spring")
    let initial = try await h.initialLink().value()
    let inApp = try await h.handleUrl("summer").value()
    XCTAssertEqual(initial?.slug, "spring")
    XCTAssertEqual(inApp?.slug, "summer")
    XCTAssertEqual(listener.slugs, ["spring", "summer"])
    XCTAssertEqual(h.server.lines, [])
  }

  // MARK: - What a link is

  func testAClickSaysWhatTheAddressSays() async throws {
    await h.open(link: nil)
    let url = "https://demo.adto.app/spring?adto_deeplink=voucher&product=camera#top"
    let listener = LinkListener(h)
    h.adto.receive(URL(string: url)!)
    await h.settle()
    let click = try XCTUnwrap(listener.clicks.first)
    XCTAssertEqual(click.originalUrl, url)
    XCTAssertEqual([click.username, click.slug], ["demo", "spring"])
    XCTAssertEqual(click.clickParams?.deepLink, "voucher")
    XCTAssertFalse(click.inApp)
    XCTAssertNil(click.error)
    let inApp = try await h.handleUrl("summer").value()
    XCTAssertEqual(inApp?.inApp, true)
  }

  func testOtherAddressesAreDroppedWithoutAWordAboutThem() async throws {
    h = Harness(wiring: .standIns)
    let listener = LinkListener(h)
    var config = Harness.config
    config.debugLogging = true
    await h.start(config)
    await h.sceneActive()
    h.server.forgetRequests()
    for text in [
      "https://example.org/private-page", "myapp://private-page/42", "https://demo.adto.app",
      "https://demo.adto.app/spring?access_token=private", "fb123456://authorize/?code=private",
    ] {
      let url = URL(string: text)!
      h.adto.receive(url)
      let answer = h.call { await $0.handleUrl(url) }
      await h.settle()
      let click = try await answer.value()
      XCTAssertNil(click, text)
    }
    XCTAssertEqual(listener.slugs, [])
    XCTAssertEqual(h.server.lines, [])
    XCTAssertTrue(h.log.debugLines.contains { $0.contains("no AdTo link") })
    XCTAssertFalse(h.log.debugLines.contains { $0.contains("private") || $0.contains("spring") })
  }

  func testABrokenAddressStopsNoOtherLink() async {
    let listener = LinkListener(h)
    await h.start()
    h.line.post { line in
      for text in ["", "not a url", "https://", "https://demo.adto.app/%FF?value=%FF%"] { line.core.receive(text) }
    }
    await h.receive("good")
    await h.sceneActive()
    XCTAssertEqual(listener.slugs.last, "good")
  }

  // MARK: - The link that started the app

  func testTheLaunchLinkIsTheOneOfTheScene() async throws {
    await h.open(link: "spring")
    await h.receive("summer")
    let initial = try await h.initialLink().value()
    XCTAssertEqual(initial?.slug, "spring")
    XCTAssertEqual(initial?.isResolved, true)
  }

  /// Asked before the SDK can know: before the scene, the screen and the settings.
  func testAnEarlyQuestionIsAnswered() async throws {
    for slug in ["spring", nil] {
      for enabled in [true, false] {
        h = Harness(wiring: .standIns)
        let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
        await h.start(enabled: enabled)
        let calls = [h.initialLink(), h.initialLink()]
        await h.settle()
        XCTAssertFalse(calls[0].isDone)
        h.connect(slug)
        await h.sceneActive()
        settings.release()
        await h.settle()
        for call in calls {
          let click = try await call.value()
          XCTAssertEqual(click?.slug, slug)
        }
      }
    }
  }

  func testWithoutALinkTheSceneIsTheAnswer() async throws {
    await h.start()
    h.connect(nil)
    let initial = try await h.initialLink().value()
    XCTAssertNil(initial)
    // The app was only sent to the background before this one.
    await h.sceneActive()
    await h.receive("spring")
    let later = try await h.initialLink().value()
    XCTAssertNil(later)
  }

  /// SwiftUI says nothing when there is no link, and hands one over a moment after
  /// the screen.
  func testWithSwiftUITheAnswerComesSoonAfterTheScreen() async throws {
    for (ms, expected) in [(1_499, "spring"), (1_500, nil)] as [(Int64, String?)] {
      h = Harness(wiring: .standIns)
      await h.start()
      await h.advance(60_000)
      let initial = h.initialLink()
      await h.sceneActive()
      XCTAssertFalse(initial.isDone)
      await h.advance(ms)
      XCTAssertEqual(initial.isDone, expected == nil)
      await h.receive("spring")
      let click = try await initial.value()
      XCTAssertEqual(click?.slug, expected, "after \(ms) ms")
    }
  }

  /// The settings can take longer than that. Then nobody waits any more after them.
  func testTheTimeForALaunchLinkBeginsWithTheScreen() async throws {
    let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
    await h.open()
    let initial = h.initialLink()
    await h.advance(1_000)
    settings.release()
    await h.advance(499)
    XCTAssertFalse(initial.isDone)
    await h.advance(1)
    XCTAssertTrue(initial.isDone)

    h = Harness(wiring: .standIns)
    let slow = h.server.holdAnswers(to: "/api/v1/sdk-config")
    await h.open()
    let late = h.initialLink()
    await h.advance(2_000)
    XCTAssertFalse(late.isDone)
    await h.receive("spring")
    slow.release()
    let click = try await late.value()
    XCTAssertEqual(click?.slug, "spring", "it came before links were worked on")

    h = Harness(wiring: .standIns)
    let none = h.server.holdAnswers(to: "/api/v1/sdk-config")
    await h.open()
    await h.advance(2_000)
    none.release()
    await h.settle()
    let over = h.initialLink()
    await h.settle()
    XCTAssertTrue(over.isDone)
  }

  func testALinkFromInsideTheAppDidNotStartIt() async throws {
    await h.start()
    let inApp = h.handleUrl("summer")
    await h.settle()
    h.connect(nil)
    await h.sceneActive()
    XCTAssertTrue(inApp.isDone)
    let initial = try await h.initialLink().value()
    XCTAssertNil(initial)
  }

  /// The app was opened with an address of its own. A link after it is a tap in the
  /// running app.
  func testAnAddressThatIsNoAdtoLinkLeavesNoLaunchLink() async throws {
    for text in ["myapp://products/42", "https://demo.adto.app/spring?id_token=x"] {
      h = Harness(wiring: .standIns)
      await h.start()
      let initial = h.initialLink()
      h.adto.receive(URL(string: text)!)
      await h.sceneActive()
      await h.receive("summer")
      let click = try await initial.value()
      XCTAssertNil(click)
      let clicks = await h.listen()
      XCTAssertEqual(clicks, ["summer"])
    }
  }

  /// On an iPad the app can have several.
  func testASecondSceneChangesNothingAboutTheLaunch() async throws {
    let listener = LinkListener(h)
    await h.open(link: "spring")
    h.connect("summer")
    await h.sceneActive()
    XCTAssertEqual(listener.slugs, ["spring", "summer"])
    let initial = try await h.initialLink().value()
    XCTAssertEqual(initial?.slug, "spring")
  }

  func testAListenerAndTheAppCanBothHaveTheLaunchLink() async throws {
    let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
    let listener = LinkListener(h)
    await h.open(link: "spring")
    let initial = h.initialLink()
    settings.release()
    let click = try await initial.value()
    await h.settle()
    XCTAssertEqual(listener.clicks, [click])
    XCTAssertEqual(h.reported("clicks"), ["spring"])
  }
}
