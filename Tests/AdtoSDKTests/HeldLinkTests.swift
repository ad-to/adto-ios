import Foundation
import XCTest

@testable import AdtoSDK

/// A link that came while nobody listened. The first listener gets it, unless the
/// app has it already, a newer one came or a minute has passed.
final class HeldLinkTests: XCTestCase {
  private var h: Harness!

  override func setUp() {
    h = Harness(wiring: .standIns)
  }

  func testTheFirstLateListenerGetsTheLaunchLinkOnce() async {
    await h.open(link: "spring")
    let first = await h.listen()
    XCTAssertEqual(first, ["spring"])
    let second = await h.listen()
    XCTAssertEqual(second, [])
  }

  func testOfTwoListenersTheFirstOneGetsIt() async {
    await h.open(link: "spring")
    let (first, second) = (LinkListener(h), LinkListener(h))
    await h.settle()
    XCTAssertEqual(first.slugs, ["spring"])
    XCTAssertEqual(second.slugs, [])
  }

  /// The line hears of a listener a moment later. One that has left by then does
  /// not take the link along.
  func testAListenerThatLeavesAtOnceLeavesTheLink() async {
    await h.open(link: "spring")
    h.jobs.pause()
    _ = h.adto.linkClicks
    h.jobs.resume()
    await h.settle()
    let next = await h.listen()
    XCTAssertEqual(next, ["spring"])
  }

  func testARepeatAfterTheListenerHasLeftIsSkipped() async {
    let early = LinkListener(h)
    await h.open(link: "spring")
    early.stop()
    await h.receive("spring")
    XCTAssertEqual(early.slugs, ["spring"])
    let later = await h.listen()
    XCTAssertEqual(later, [])
  }

  func testItIsHeldForAMinute() async {
    for (ms, expected) in [(59_999, ["spring"]), (60_000, [])] as [(Int64, [String])] {
      h = Harness(wiring: .standIns)
      await h.open(link: "spring")
      // The user can change this clock, and it does not count.
      h.time.moveWallClock(byMs: 3_600_000)
      await h.advance(ms)
      let clicks = await h.listen()
      XCTAssertEqual(clicks, expected, "after \(ms) ms")
      let initial = try? await h.initialLink().value()
      XCTAssertEqual(initial?.slug, "spring", "the launch link itself does not expire")
    }
  }

  func testTheMinuteBeginsWhenTheLinkIsReady() async {
    let details = h.holdDetails(of: "spring")
    await h.open(link: "spring")
    await h.advance(3_000)
    details.release()
    await h.advance(59_000)
    let clicks = await h.listen()
    XCTAssertEqual(clicks, ["spring"])
  }

  func testALaterTapOnTheSameLinkIsANewOne() async throws {
    await h.open(link: "spring")
    let initial = try await h.initialLink().value()
    await h.advance(10_001)
    await h.receive("spring")
    let listener = LinkListener(h)
    await h.settle()
    XCTAssertEqual(listener.slugs, ["spring"])
    XCTAssertNotEqual(listener.clicks.first?.receivedAt, initial?.receivedAt)
  }

  // MARK: - Links from inside the app

  func testALinkFromInsideTheAppIsNotHeldAndDropsAnOlderOne() async throws {
    await h.open(link: "spring")
    let click = try await h.handleUrl("summer").value()
    XCTAssertEqual(click?.slug, "summer")
    let clicks = await h.listen()
    XCTAssertEqual(clicks, [])
  }

  func testAnOlderLinkTappedAgainInsideTheAppDropsANewerOne() async throws {
    await h.open(link: "spring")
    await h.receive("summer")
    let click = try await h.handleUrl("spring").value()
    XCTAssertEqual(click?.slug, "spring")
    let clicks = await h.listen()
    XCTAssertEqual(clicks, [])
  }

  func testASlowLinkFromInsideTheAppLeavesANewerOne() async throws {
    await h.open(link: "spring")
    let details = h.holdDetails(of: "winter")
    let inApp = h.handleUrl("winter")
    await h.settle()
    await h.receive("summer")
    details.release()
    let click = try await inApp.value()
    XCTAssertEqual(click?.slug, "winter")
    let clicks = await h.listen()
    XCTAssertEqual(clicks, ["summer"])
  }

  func testALinkOlderThanOneFromInsideTheAppIsNotHeldWhenItIsReady() async throws {
    let details = h.holdDetails(of: "spring")
    await h.open(link: "spring")
    _ = try await h.handleUrl("summer").value()
    details.release()
    let clicks = await h.listen()
    XCTAssertEqual(clicks, [])
  }

  /// The caller has it. A listener that comes while it still waits for an older
  /// link would take the user there a second time.
  func testAListenerThatComesLaterDoesNotGetALinkFromInsideTheApp() async throws {
    let details = h.holdDetails(of: "spring")
    await h.open(link: "spring")
    _ = try await h.handleUrl("summer").value()
    let listener = LinkListener(h)
    details.release()
    await h.settle()
    XCTAssertEqual(listener.slugs, ["spring"])
  }

  // MARK: - The newest one

  func testASlowLaunchLinkDoesNotReplaceALaterTap() async {
    let details = h.holdDetails(of: "spring")
    await h.open(link: "spring")
    await h.receive("summer")
    details.release()
    let clicks = await h.listen()
    XCTAssertEqual(clicks, ["summer"])
  }

  /// The line hears of a new listener a moment later. A link in that moment goes to
  /// it directly, and the older one must not follow.
  func testANewLinkGoesBeforeAnOlderHeldOne() async {
    await h.open(link: "spring", enabled: false)
    h.jobs.pause()
    h.adto.receive(Harness.link("summer"))
    let listener = LinkListener(h)
    h.jobs.resume()
    await h.settle()
    XCTAssertEqual(listener.slugs, ["summer"])
  }

  func testNothingOlderIsHeldAfterAListenerGotANewerOne() async {
    await h.open(link: nil)
    let details = h.holdDetails(of: "winter")
    let listener = LinkListener(h)
    let inApp = h.handleUrl("winter")
    await h.settle()
    listener.stop()
    await h.receive("spring")
    details.release()
    await h.settle()
    XCTAssertTrue(inApp.isDone)
    let clicks = await h.listen()
    XCTAssertEqual(clicks, ["spring"], "the newer link")
  }

  // MARK: - The app reads the launch link itself

  func testALaunchLinkThatTheAppReadGoesToNoLaterListener() async throws {
    await h.open(link: "spring")
    let first = try await h.initialLink().value()
    XCTAssertEqual(first?.slug, "spring")
    let clicks = await h.listen()
    XCTAssertEqual(clicks, [])
    let second = try await h.initialLink().value()
    XCTAssertEqual(second, first)
  }

  func testTheSameWhenItIsReadBeforeItIsReady() async throws {
    let details = h.holdDetails(of: "spring")
    await h.open(link: "spring")
    let initial = h.initialLink()
    await h.settle()
    XCTAssertFalse(initial.isDone)
    details.release()
    let click = try await initial.value()
    XCTAssertEqual(click?.slug, "spring")
    let clicks = await h.listen()
    XCTAssertEqual(clicks, [])
  }

  func testReadingTheLaunchLinkLeavesALaterTapForTheListener() async throws {
    await h.open(link: "spring")
    await h.receive("summer")
    let initial = try await h.initialLink().value()
    XCTAssertEqual(initial?.slug, "spring")
    let clicks = await h.listen()
    XCTAssertEqual(clicks, ["summer"])
  }

  func testReadingAnOldLaunchLinkLeavesANewTapOnTheSameLink() async throws {
    await h.open(link: "spring")
    await h.advance(11_000)
    await h.receive("spring")
    _ = try await h.initialLink().value()
    let clicks = await h.listen()
    XCTAssertEqual(clicks, ["spring"])
  }

  /// A screen that asked and is gone has not opened the link.
  func testACallerThatWasCancelledLeavesTheLaunchLink() async {
    let details = h.holdDetails(of: "spring")
    await h.open(link: "spring")
    let end = Answer<Void>()
    h.jobs.start { [adto = h.adto] in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { _ = await adto.getInitialLink() }
        await end.value()
        group.cancelAll()
      }
    }
    await h.settle()
    end.give(())
    await h.settle()
    details.release()
    let clicks = await h.listen()
    XCTAssertEqual(clicks, ["spring"])
  }

  /// The cancel comes from another thread, so it can also come while the line gives
  /// the answer. Either the caller has the link then or the next listener.
  func testACancelInTheMomentOfTheAnswerLosesNoLink() async {
    for _ in 0..<1_000 {
      h = Harness(wiring: .standIns)
      await h.open(link: "spring", enabled: false)
      let answer = Answer<AdtoLinkClick>()
      let isAtTheAnswer = Locked(false)
      let canceller = Thread {
        while !isAtTheAnswer.withLock({ $0 }) {}
        answer.give(nil)
      }
      canceller.start()
      await h.core { core in
        isAtTheAnswer.withLock { $0 = true }
        core.slots.links.initialLink(answer)
      }
      let click = await answer.value()
      let clicks = await h.listen()
      XCTAssertEqual(clicks, click == nil ? ["spring"] : [])
    }
  }

  // MARK: - What does not count

  func testOtherAddressesDoNotReplaceAHeldLink() async {
    await h.open(link: "spring")
    h.adto.receive(URL(string: "https://example.org/not-adto")!)
    h.adto.receive(URL(string: "https://demo.adto.app/summer?access_token=secret")!)
    let clicks = await h.listen()
    XCTAssertEqual(clicks, ["spring"])
  }

  func testAReportAfterAYesDoesNotDeliverTheLinkAgain() async throws {
    await h.open(link: "spring", enabled: false)
    XCTAssertEqual(h.server.lines, [])
    let clicks = await h.listen()
    XCTAssertEqual(clicks, ["spring"])
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.reported("clicks"), ["spring"])
    let again = await h.listen()
    XCTAssertEqual(again, [])
  }

  /// It is on its way to the app, and that needs no consent.
  func testANoLeavesTheHeldLink() async throws {
    await h.open(link: "spring")
    try await h.adto.setEnabled(false)
    let clicks = await h.listen()
    XCTAssertEqual(clicks, ["spring"])
  }

  func testANewProcessHoldsNothing() async throws {
    await h.open(link: "spring")
    await h.relaunch()
    await h.open(link: nil)
    let clicks = await h.listen()
    XCTAssertEqual(clicks, [])
    let initial = try await h.initialLink().value()
    XCTAssertNil(initial)
    XCTAssertEqual(h.reported("clicks"), [])
  }
}
