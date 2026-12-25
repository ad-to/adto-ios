import Foundation
import XCTest

@testable import AdtoSDK

/// Links with their real reports: what the click says, and when what is sent.
final class LinkTimingTests: XCTestCase {
  private static let clicks = "/api/v1/clicks"
  private static let opens = "/api/v1/app-opens"
  private static let settings = "/api/v1/sdk-config"

  private var h: Harness!

  private static let ownDomain: AdtoConfig = {
    var config = Harness.config
    config.linkDomains = ["go.acme.app"]
    return config
  }()
  private static let ownLink = URL(string: "https://go.acme.app/spring")!

  override func setUp() {
    h = Harness()
  }

  private var clicks: [JsonObject] { h.server.requests(to: Self.clicks).compactMap { $0.body?.object } }

  // MARK: - The click

  func testEveryFieldOfAClick() async throws {
    var noDeviceTier = Harness.config
    noDeviceTier.collect = []
    let device = #""device_id":"0A1B2C3D-0000-4000-8000-000000000001","device_model":"iPhone16,1","#
    for (config, device) in [(Harness.config, device), (noDeviceTier, "")] {
      h = Harness()
      await h.start(config)
      h.adto.receive(URL(string: "https://demo.adto.app/spring?adto_click=abcdefgh1234&utm_source=mail")!)
      await h.advance(3_000)
      await h.sceneActive()
      guard clicks.count == 1 else { return XCTFail("\(clicks.count) clicks") }
      var click = clicks[0]
      let session = try XCTUnwrap(click["session_id"]?.string)
      XCTAssertNotNil(session.range(of: #"^1798200003000_[0-9]{1,4}$"#, options: .regularExpression), session)
      click["session_id"] = nil
      XCTAssertEqual(
        Json.object(click),
        Json(
          #"{"click_id":"abcdefgh1234","client_click_time":"2026-12-25T12:00:00.000Z",\#(device)"device_type":"mobile","#
            + #""is_mobile_app":true,"language":"en_US","link_params":{"adto_click":"abcdefgh1234"},"#
            + #""metadata":{"sdk_version":"\#(SDKVersion.current)","timestamp":"2026-12-25T12:00:03.000Z"},"#
            + #""os_version":"17.5.1","platform":"ios","slug":"spring","utm_source":"mail"}"#))
      if device.isEmpty {
        XCTAssertFalse(h.device.reads.contains { [.deviceID, .hardware].contains($0) })
      }
    }
  }

  func testAClickWithNothingButTheLink() async {
    h.device.values.vendorID = nil
    h.device.values.hardware = nil
    h.device.values.osVersion = nil
    h.device.values.language = nil
    await h.open(link: "spring")
    XCTAssertEqual(
      clicks.first?.pairs.map(\.key),
      ["client_click_time", "device_type", "is_mobile_app", "metadata", "platform", "session_id", "slug"])
  }

  func testAClickCarriesTheParametersOfAdToAndNeverTheRestOfTheAddress() async {
    h.adto.initialize(Harness.config)
    h.adto.receive(
      URL(
        string: "https://demo.adto.app/spring?adto_campaign=chat&utm_source=mail&email=ana%40example.com"
          + "&utm_term=a%2Bb+c%2520d&utm_own=1&adto_label=%C3%A4&adto_label=last&UTM_medium=x#top")!)
    await h.sceneActive()
    let click = clicks.first
    XCTAssertEqual(
      click?["link_params"], .object(["adto_campaign": .string("chat"), "adto_label": .string("last")]))
    XCTAssertEqual(click?["utm_source"], .string("mail"))
    XCTAssertEqual(click?["utm_term"], .string("a+b c%20d"), "decoded once")
    XCTAssertEqual(click?["utm_own"], .string("1"))
    XCTAssertNil(click?["UTM_medium"])
    let sent = click.map { Json.object($0).text } ?? ""
    for word in ["email", "example.com", "top", "https"] { XCTAssertFalse(sent.contains(word), word) }
  }

  func testAClickIsStillSentWhenAReadHangs() async {
    for (read, field) in [
      (FakeDevice.Read.deviceID, "device_id"), (.osVersion, "os_version"), (.hardware, "device_model"),
    ] {
      h = Harness()
      h.saveSettings()
      _ = h.device.hold(read)
      await h.open(link: "spring")
      await h.advance(1_499)
      XCTAssertEqual(clicks, [])
      await h.advance(1)
      XCTAssertEqual(clicks.count, 1)
      for name in ["device_id", "os_version", "device_model"] {
        XCTAssertEqual(clicks.first?[name] == nil, name == field, name)
      }
    }
  }

  func testTheLogNamesNoLink() async {
    var config = Harness.config
    config.debugLogging = true
    h.server.reply(to: Self.clicks, .error(410, "link_paused"))
    h.server.reply(to: Self.opens, .error(410, "link_paused"))
    await h.start(config)
    h.adto.receive(Harness.link("spring"))
    await h.sceneActive()
    XCTAssertEqual(h.log.debugLines.filter { $0.contains("HTTP 410") }.count, 2)
    for line in h.log.debugLines + h.log.warnings {
      for word in ["spring", "demo", "adto.app", "refused", "0A1B2C3D"] { XCTAssertFalse(line.contains(word), line) }
    }
  }

  // MARK: - Where it leads

  func testTheQuestionWhereALinkLeadsNamesNobody() async {
    let listener = LinkListener(h)
    h.adto.initialize(Harness.config)
    h.adto.receive(URL(string: "https://demo.adto.app/a%20b%3Fc?utm_source=x")!)
    await h.sceneActive()
    let request = h.server.requests.first { $0.path.contains("/resolve/") }
    XCTAssertEqual(request?.method, "GET")
    XCTAssertEqual(request?.path, "/api/v1/resolve/demo/a b?c", "encoded, or the ? would end the path")
    XCTAssertEqual(request?.headers, ["user-agent": SDKVersion.identity])
    XCTAssertEqual(request?.query, [:])
    XCTAssertNil(request?.bytes)
    XCTAssertEqual(listener.clicks.first?.linkResolution?.target, "https://example.com/s")
  }

  func testOnlyAnAnswerOfTheServerSaysWhereALinkLeads() async {
    await h.open()
    h.server.tellsTime = false
    let listener = LinkListener(h)
    await h.receive("spring")
    XCTAssertEqual(listener.slugs, ["spring"])
    XCTAssertEqual(listener.clicks.map(\.isResolved), [false])
  }

  func testALinkWithoutDetailsStillReachesTheApp() async {
    for reply in [FakeServer.Reply.error(404, "not_found"), .fails(.dns), .json("{}"), .json("")] {
      h = Harness()
      h.server.reply(to: "/api/v1/resolve/*/*", reply)
      let listener = LinkListener(h)
      await h.open(link: "spring")
      XCTAssertEqual(listener.slugs, ["spring"])
      XCTAssertNil(listener.clicks.first?.linkResolution)
      XCTAssertNil(listener.clicks.first?.error)
      XCTAssertEqual(h.reported("clicks"), ["spring"])
    }
  }

  func testALinkReachesTheAppWithoutDetailsAfterFourSeconds() async {
    _ = h.holdDetails(of: "spring")
    let listener = LinkListener(h)
    await h.open(link: "spring")
    XCTAssertEqual(h.reported("clicks"), ["spring"], "reported at once")
    await h.advance(3_999)
    XCTAssertEqual(listener.slugs, [])
    await h.advance(1)
    XCTAssertEqual(listener.clicks.map(\.isResolved), [false])
  }

  func testLaterLinksFollowTheLaunchLinkAlsoWhenItResolvesLast() async {
    let details = h.holdDetails(of: "spring")
    let listener = LinkListener(h)
    await h.open(link: "spring")
    await h.receive("summer")
    XCTAssertEqual(listener.slugs, [])
    details.release()
    await h.settle()
    XCTAssertEqual(listener.slugs, ["spring", "summer"])
    XCTAssertTrue(listener.clicks.allSatisfy(\.isResolved))
  }

  func testAMalformedLinkDoesNotStopTheNextOne() async {
    let listener = LinkListener(h)
    await h.start()
    h.line.post { $0.core.receive("https://demo.adto.app/bad?utm_source=%FF&adto_label=%") }
    await h.receive("good")
    await h.sceneActive()
    XCTAssertEqual(listener.slugs, ["bad", "good"])
    XCTAssertEqual(clicks.first?["utm_source"], .string("%FF"))
    XCTAssertEqual(h.reported("app-opens"), ["bad", "good"])
  }

  // MARK: - The account's own domain

  func testALinkOfTheOwnDomainIsTheAccountsNamedByTheSettings() async {
    await h.start(Self.ownDomain)
    h.adto.receive(Self.ownLink)
    await h.sceneActive()
    XCTAssertEqual(h.reported("clicks"), ["spring"])
    XCTAssertEqual(h.server.requests(to: Self.opens).map { $0.body?.object?["username"] }, [.string("acme")])
    XCTAssertEqual(h.server.requests(to: "/api/v1/resolve/acme/spring").count, 1)
  }

  func testBeforeTheServerNamesTheAccountALinkStillCounts() async {
    h.server.reply(to: Self.settings, .fails(.connection))
    await h.start(Self.ownDomain)
    h.adto.receive(Self.ownLink)
    await h.sceneActive()
    XCTAssertEqual(h.reported("clicks"), ["spring"])
    XCTAssertEqual(h.server.requests(to: Self.opens).map { $0.body?.object?["username"] }, [.string("")])
    XCTAssertFalse(h.server.lines.contains { $0.contains("/resolve/") })
  }

  func testANoDuringTheLookUpOfTheAccountEndsIt() async throws {
    h.server.reply(to: Self.settings, .fails(.connection))
    await h.start(Self.ownDomain)
    await h.sceneActive()
    let settings = h.server.holdAnswers(to: Self.settings)
    h.server.reply(to: Self.settings, .wire("sdk-config"))
    let listener = LinkListener(h)
    h.adto.receive(Self.ownLink)
    await h.settle()
    try await h.adto.setEnabled(false)
    settings.release()
    await h.advance(5_000)
    XCTAssertEqual(listener.slugs, ["spring"])
    XCTAssertEqual(h.reported("clicks") + h.reported("app-opens"), [])
    XCTAssertFalse(h.server.lines.contains { $0.contains("/resolve/") })
  }

  // MARK: - A wrong clock

  func testReportsThatTheServerRefusedForTheClockAreSentOnceMore() async {
    h.saveSettings()
    h.server.aheadMs = -5 * 3_600_000
    h.server.answer { [server = h.server] request in
      guard let signedAt = request.signedAt else { return nil }
      return abs(signedAt * 1_000 - server.nowMs) > 1_800_000 ? .error(401, "stale_timestamp") : nil
    }
    // The answers that would tell the time before the reports leave.
    for path in [FakeServer.installs, FakeServer.pings, "/api/v1/resolve/demo/spring"] {
      _ = h.server.holdAnswers(to: path)
    }
    await h.open(link: "spring")
    for path in [Self.clicks, Self.opens] {
      let sent = h.server.requests(to: path)
      XCTAssertEqual(sent.map { $0.signedAt.map { $0 * 1_000 - h.time.wallMs() } }, [0, -5 * 3_600_000], path)
      XCTAssertEqual(sent.first?.body?.object?["session_id"], sent.last?.body?.object?["session_id"], path)
      XCTAssertEqual(sent.first?.body?.object?["metadata"], sent.last?.body?.object?["metadata"], path)
    }
  }

  func testAnotherRefusalIsNotSentAgain() async {
    h.server.reply(to: Self.clicks, .error(401, "invalid_signature"))
    h.server.reply(to: Self.opens, .error(401, "invalid_signature"))
    await h.open(link: "spring")
    await h.advance(600_000)
    XCTAssertEqual(h.reported("clicks"), ["spring"])
    XCTAssertEqual(h.reported("app-opens"), ["spring"])
  }

  func testAReportRefusedForTheClockIsNotSentAgainAfterANo() async throws {
    for thenYes in [false, true] {
      for path in [Self.clicks, Self.opens] {
        h = Harness()
        h.saveSettings()
        h.server.aheadMs = 3 * 3_600_000
        h.server.reply(to: path, .error(401, "stale_timestamp"))
        let answer = h.server.holdAnswers(to: path)
        await h.open(link: "spring")
        try await h.adto.setEnabled(false)
        if thenYes { try await h.adto.setEnabled(true) }
        answer.release()
        await h.settle()
        XCTAssertEqual(h.server.requests(to: path).count, 1, path)
      }
    }
  }

  // MARK: - A no

  /// Before, during and after each read of the phone and each request, also with a yes
  /// or two right after it.
  func testNothingIsReportedAfterANoAtAnyMoment() async throws {
    for answers in [[false], [false, true], [false, true, true]] {
      for steps in 0..<200 {
        h = Harness()
        h.saveSettings()
        await h.open()
        h.server.forgetRequests()
        let listener = LinkListener(h)
        await h.settle()
        h.jobs.pause()
        h.adto.receive(Harness.link("spring"))
        let isOver = (0..<steps).contains { _ in !h.jobs.step() }
        let atTheNo = Locked(0)
        h.line.post { [server = h.server] line in
          _ = line.core.setEnabled(false)
          atTheNo.withLock { $0 = server.requests.count }
          for answer in answers.dropFirst() { _ = line.core.setEnabled(answer) }
        }
        h.jobs.resume()
        await h.advance(10_000)
        let place = "\(answers) after \(steps) steps"
        let late = h.server.requests.dropFirst(atTheNo.withLock { $0 }).map(\.path).filter { $0 != FakeServer.pings }
        XCTAssertEqual(late, [], place)
        XCTAssertEqual(listener.slugs, ["spring"], place)
        let (open, permits) = await h.core { ($0.state.lastOpen, $0.openPermits) }
        XCTAssertNil(open, place)
        XCTAssertEqual(permits, 0, place)
        if isOver { break }
        XCTAssertLessThan(steps, 199, "the work never ended")
      }
    }
  }

  func testANoStopsARequestThatHasNotLeftThePhone() async throws {
    let resolve = "/api/v1/resolve/demo/spring"
    for path in [Self.clicks, Self.opens, resolve] {
      for isConnecting in [false, true] {
        h = Harness()
        let hold = isConnecting ? h.server.holdConnection(to: path) : h.server.holdStart(of: path)
        await h.open(link: "spring")
        XCTAssertEqual(h.server.requests(to: path).count, 0)
        try await h.adto.setEnabled(false)
        hold.release()
        await h.settle()
        XCTAssertEqual(h.server.requests(to: path).count, 0, path)
        XCTAssertEqual(h.server.notSent.filter { $0.hasSuffix(path) }.count, 1, path)
      }
    }
  }

  func testALinkFromBeforeANoIsNotReportedByALaterYes() async throws {
    await h.start()
    await h.receive("spring")
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await h.receive("summer")
    await h.sceneActive()
    XCTAssertEqual(h.reported("clicks"), ["summer"])
    XCTAssertEqual(h.reported("app-opens"), ["summer"])
    let open = await h.core { $0.state.lastOpen?.slug }
    XCTAssertEqual(open, "summer")
  }

  /// The process can end at each moment. No later launch reports the link again.
  func testTheProcessEndsAtAnyMoment() async throws {
    for steps in 0..<200 {
      h = Harness()
      h.saveSettings()
      await h.open()
      h.server.forgetRequests()
      h.jobs.pause()
      h.adto.receive(Harness.link("spring"))
      let isOver = (0..<steps).contains { _ in !h.jobs.step() }
      h.process.close()
      h.jobs.resume()
      await h.settle()
      let sent = h.reported("app-opens")
      let saved = h.saved("last_open")?.object?["slug"]
      if !sent.isEmpty { XCTAssertEqual(saved, .string("spring"), "after \(steps) steps") }
      await h.relaunch()
      await h.open()
      h.adto.trackEvent("later")
      await h.flush()
      XCTAssertEqual(h.reported("clicks") + h.reported("app-opens"), [])
      XCTAssertEqual(h.sentEvents.map { $0["open_slug"] }, [saved])
      if isOver { break }
      XCTAssertLessThan(steps, 199, "the work never ended")
    }
  }
}
