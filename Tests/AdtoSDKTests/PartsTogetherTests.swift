import XCTest

@testable import AdtoSDK

/// The install, the events and the links with each other, not with small parts in their
/// place.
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
      let h = Harness()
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

  // MARK: - What brought the install

  /// A file that says the install is registered but not under which id. The server then
  /// tells one by the device id, which can be that of an earlier install.
  func testAnIdFromTheAttributionGetsNoClaim() async throws {
    let h = Harness.withALink(nil, .complete)
    h.device.values.appleAdsToken = Claims.token
    h.disk[.install] = SavedInstall.text("tracked", agoMs: 86_400_000)
    h.server.reply(to: "/api/v1/attribution", .wire("attribution"))
    let token = h.device.hold(.appleAdsToken)
    await h.open(Claims.withToken)
    let call = h.call { try await $0.getAttributionData() }
    await h.settle()
    let install = try await call.value()
    let kept = await h.core { $0.installID }
    XCTAssertNotNil(kept)
    XCTAssertEqual(kept, install?.installId)
    XCTAssertEqual(token.waiting, 1)
    token.release()
    await h.settle()
    XCTAssertEqual(h.server.claims.map(\.path), [])
    XCTAssertEqual(h.savedInstall?["asa_claimed"], .bool(false))
  }

  /// The phone does not tell its date, so the files can have come with the backup of
  /// another one.
  func testWithoutThePhonesDateOnlyEventsNameWhatABackupMayHaveBrought() async throws {
    let h = Harness.withALink(nil, .complete)
    h.device.values.appleAdsToken = Claims.token
    let dates = h.device.values.installDates
    h.device.values.installDates?.documentsCreatedMs = nil
    h.disk[.install] = SavedInstall.text(
      "tracked", agoMs: 1_000, ["install_id": .string("other-phone"), "package_first_install_ts": .int(5)])
    h.disk[.sdkState] = #"{"install_id":"other-phone"}"#
    var config = Claims.withToken
    config.collect = [.appleSearchAdsToken]
    await h.start(config)
    await h.sceneActive()
    await h.receive("spring")
    h.adto.trackEvent("a")
    await h.flush()
    let call = h.call { try await $0.getAttributionData() }
    await h.advance(10_000)
    let install = try await call.value()
    XCTAssertNil(install)
    XCTAssertEqual(h.server.requests(to: "/api/v1/attribution").count, 0)
    XCTAssertEqual(h.server.claims.map(\.path), [])
    XCTAssertEqual(h.server.requests(to: "/api/v1/app-opens").map { $0.body?.object?["install_id"] }, [nil])
    XCTAssertEqual(
      h.server.requests(to: "/api/v1/events").map { $0.body?.object?["install_id"] }, [.string("other-phone")])

    // The next launch hears it, and this install is registered.
    await h.relaunch()
    h.device.values.installDates = dates
    await h.start(config)
    await h.sceneActive()
    XCTAssertEqual(h.server.installs.count, 1)
  }

  /// The user copied the link, installed the app, and then opened it with the same link.
  /// It counts as an open and as what brought the install, and the app gets it once.
  func testALinkThatOpenedTheAppCanBeOnThePasteboardToo() async {
    for isLate in [false, true] {
      let h = Harness.withALink(Claims.link, .complete)
      h.server.reply(to: FakeServer.installs, isLate ? Claims.answer() : Claims.credited)
      h.server.reply(to: Claims.anyPath, Claims.upgraded)
      let question = h.device.hold(.pasteboardLink)
      if !isLate { question.release() }
      let listener = LinkListener(h)
      await h.open(link: "spring?adto_click=abcdefgh1234")
      h.adto.trackEvent("a")
      await h.advance(6_000)
      XCTAssertEqual(h.reported("clicks"), ["spring"], "it does not wait for the question")
      XCTAssertEqual(h.reported("app-opens"), ["spring"])
      question.release()
      await h.settle()
      await h.flush()
      XCTAssertEqual(h.server.installs.map { $0["clipboard_url"] }, [isLate ? nil : .string(Claims.link)])
      XCTAssertEqual(h.server.claimBodies, isLate ? [Claims.linkClaim] : [])
      XCTAssertNil(h.device.values.pasteboardLink)
      XCTAssertEqual(listener.slugs, ["spring"])
      XCTAssertEqual(h.reported("clicks"), ["spring"])
      XCTAssertEqual(h.reported("app-opens"), ["spring"])
      XCTAssertEqual(fields(h.sentEvents, "event_name", "open_slug", "open_click_id"), ["a spring abcdefgh1234"])
    }
  }

  /// While the paste question is open the server can only tell of an earlier install.
  func testTheAttributionWhileTheInstallWaitsForThePasteQuestion() async throws {
    let h = Harness.withALink(Claims.link, .complete)
    h.server.reply(to: "/api/v1/attribution", .wire("attribution"))
    h.server.reply(to: Claims.anyPath, Claims.upgraded)
    let question = h.device.hold(.pasteboardLink)
    await h.open()
    let early = h.call { try await $0.getAttributionData() }
    await h.settle()
    let earlier = try await early.value()
    XCTAssertNotNil(earlier)
    let kept = await h.core { $0.installID }
    XCTAssertNil(kept, "no report may name it")
    await h.advance(6_000)
    question.release()
    await h.settle()
    XCTAssertEqual(h.server.claims.map(\.path), [Claims.path(Claims.id)])
    let late = h.call { try await $0.getAttributionData() }
    await h.settle()
    let install = try await late.value()
    XCTAssertEqual(install?.claim, "upgraded", "the newest answer, without a request")
    XCTAssertEqual(h.server.requests(to: "/api/v1/attribution").count, 1)
  }

  // MARK: - A phone that does not answer

  func testNoPartWaitsLongerThanItsLimit() async throws {
    let h = Harness.withALink(Claims.link, .complete)
    let reads: [FakeDevice.Read] = [
      .appInfo, .installDates, .deviceID, .pasteboardHasLink, .appleAdsToken, .connectionType, .osVersion, .hardware,
      .screen, .displaySettings,
    ]
    for read in reads { _ = h.device.hold(read) }
    await h.start(Claims.withToken)
    h.connect("spring")
    await h.sceneActive()
    let link = h.call { try await $0.createLink(AdtoLinkRequest(slug: "summer")) }
    let diagnostics = h.call { await $0.diagnostics() }
    await h.advance(1_499)
    XCTAssertEqual(h.reported("clicks") + h.reported("app-opens"), [])
    XCTAssertFalse(link.isDone)
    XCTAssertFalse(diagnostics.isDone)
    await h.advance(1)
    XCTAssertEqual(h.reported("clicks") + h.reported("app-opens"), ["spring", "spring"])
    XCTAssertTrue(link.isDone)
    XCTAssertTrue(diagnostics.isDone)
    await h.advance(10_000)
    XCTAssertEqual(h.server.installs.count, 1)
  }
}
