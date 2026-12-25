import XCTest

@testable import AdtoSDK

/// The install, the events and the links with each other, not with small parts in their
/// place. Only the reports of links have one, because they are not built yet.
final class PartsTogetherTests: XCTestCase {
  private static let events = "/api/v1/events"
  private static let id = "00000002-0000-4000-8000-000000000000"

  private func installIDs(_ h: Harness) -> [Json?] {
    h.server.requests(to: Self.events).map { $0.body?.object?["install_id"] }
  }

  func testEventsFromBeforeTheInstallIsAnsweredLeaveAfterItWithItsId() async {
    let h = Harness()
    let answer = h.server.holdAnswers(to: FakeServer.installs)
    await h.start()
    h.adto.trackEvent("before the screen")
    await h.sceneActive()
    h.adto.identify(customerId: "c")
    h.adto.trackEvent("while it is on its way")
    await h.flush()
    await h.advance(10_000)
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(h.sentEvents, [])
    answer.release()
    await h.settle()
    await h.flush()
    XCTAssertEqual(
      fields(h.sentEvents, "type", "event_name", "customer_id"),
      ["custom before the screen -", "identify - c", "custom while it is on its way c"])
    XCTAssertEqual(Set(installIDs(h).map { $0?.string }), [Self.id])
    XCTAssertEqual(h.disk.events, [])
  }

  /// The server keeps the events of the batch that names the lost install, so that one
  /// is not sent again. All later ones wait for the new id.
  func testABatchThatNamesALostInstallEndsInANewOneWhoseIdTheNextBatchCarries() async {
    let h = Harness()
    h.saveSettings()
    h.disk[.install] = SavedInstall.text("tracked", agoMs: 1_000, ["install_id": .string("lost")])
    h.disk[.sdkState] = #"{"install_id":"lost"}"#
    h.server.answer { request in
      guard request.path == Self.events, request.body?.object?["install_id"] == .string("lost") else { return nil }
      return .json(#"{"accepted":1,"code":"install_not_found","action":"reregister"}"#)
    }
    let answer = h.server.holdAnswers(to: FakeServer.installs)
    await h.open()
    XCTAssertEqual(h.server.installs.count, 0)
    h.adto.trackEvent("a")
    await h.flush()
    XCTAssertEqual(h.server.installs.map { $0["recovered_from"] }, [.string("lost")])
    h.adto.trackEvent("b")
    await h.flush()
    XCTAssertEqual(fields(h.sentEvents, "event_name"), ["a"], "the next one waits")
    answer.release()
    await h.settle()
    XCTAssertEqual(fields(h.sentEvents, "event_name"), ["a", "b"])
    XCTAssertEqual(installIDs(h), [.string("lost"), .string(Self.id)])
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(h.disk.events, [])
  }

  func testALinkThatOpenedTheAppBeforeTheInstallIsAnsweredIsReported() async {
    for reply in [FakeServer.Reply.wire("install-verdict-organic"), .error(400, "no")] {
      let h = Harness(wiring: .installAndStandIns)
      h.server.reply(to: FakeServer.installs, reply)
      let answer = h.server.holdAnswers(to: FakeServer.installs)
      let listener = LinkListener(h)
      await h.open(link: "spring")
      XCTAssertEqual(h.server.installs.count, 1)
      XCTAssertEqual(h.savedInstall?["status"], .string("pending"))
      answer.release()
      await h.advance(60_000)
      XCTAssertEqual(h.reported("clicks"), ["spring"])
      XCTAssertEqual(h.reported("app-opens"), ["spring"])
      XCTAssertEqual(listener.slugs, ["spring"])
      XCTAssertEqual(h.server.installs.count, 1)
    }
  }
}
