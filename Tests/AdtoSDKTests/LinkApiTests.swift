import Foundation
import XCTest

@testable import AdtoSDK

/// The app's own calls about links.
final class LinkApiTests: XCTestCase {
  private static let links = "/api/v1/links"
  private static let referrals = "/api/v1/referral-links"

  /// What says that this app makes the link.
  private static let thisApp = #""package_name":"app.adto.harness","platform":"ios""#

  private var h: Harness!

  override func setUp() async throws {
    h = Harness()
    h.server.reply(to: Self.links, .json(FakeServer.Reply.wire("link").body, status: 201))
    h.server.reply(to: Self.referrals, .json(FakeServer.Reply.wire("link").body, status: 201))
  }

  private func create(_ request: AdtoLinkRequest) async throws -> AdtoLink {
    let call = h.call { try await $0.createLink(request) }
    await h.settle()
    return try await call.value()
  }

  private func error<Value: Sendable>(_ work: @escaping @Sendable (Adto) async throws -> Value) async -> AdtoError? {
    let call = h.call(work)
    await h.settle()
    do {
      _ = try await call.value()
      return nil
    } catch {
      return error as? AdtoError
    }
  }

  private static let calls: [(path: String, call: @Sendable (Adto) async throws -> Void)] = [
    (links, { _ = try await $0.createLink(AdtoLinkRequest(slug: "spring")) }),
    (referrals, { _ = try await $0.createReferralLink(customerId: "alice") }),
    ("/api/v1/resolve/demo/spring", { _ = try await $0.resolveLink(username: "demo", slug: "spring") }),
  ]

  // MARK: - What is sent

  func testEveryFieldOfANewLink() async throws {
    await h.start()
    var request = AdtoLinkRequest(slug: "spring")
    request.target = "https://example.com/s"
    request.metadata = [
      "screen": "sale", "n": 3, "price": .double(9.5), "tags": ["a", nil, .double(.nan)], "in": ["deep": true],
      "day": .date(IsoTime.date(ms: 1_798_200_000_000)), "none": .double(.infinity), "null": nil,
    ]
    request.appId = "app"
    request.iosDeepLinkPath = "products/42"
    request.androidDeepLinkPath = "products/43"
    request.iosRedirectUrl = "https://example.com/ios"
    request.androidRedirectUrl = "https://example.com/android"
    request.fallbackUrl = "https://example.com/web"
    request.ogTitle = "Title"
    request.ogDescription = "Text"
    request.ogImageUrl = "https://example.com/i.png"
    request.label = "l"
    request.campaign = "c"
    request.adgroup = "a"
    request.creative = "v"
    let link = try await create(request)
    XCTAssertEqual(link.url, "https://acme.adto.app/spring")
    XCTAssertEqual(link.metadata, ["screen": "sale"])
    XCTAssertEqual(h.server.lines, ["POST /api/v1/links"])
    XCTAssertEqual(
      h.server.requests.first?.body,
      Json(
        #"""
        {"slug":"spring","target":"https://example.com/s","app_id":"app","ios_deep_link_path":"products/42",
        "android_deep_link_path":"products/43","ios_redirect_url":"https://example.com/ios",
        "android_redirect_url":"https://example.com/android","fallback_url":"https://example.com/web",
        "og_title":"Title","og_description":"Text","og_image_url":"https://example.com/i.png","label":"l",
        "campaign":"c","adgroup":"a","creative":"v","package_name":"app.adto.harness","platform":"ios",
        "metadata":{"screen":"sale","n":3,"price":9.5,"tags":["a",null,null],"in":{"deep":true},
        "day":"2026-12-25T12:00:00.000Z","null":null}}
        """#))
    let headers = h.server.requests.first?.headers
    XCTAssertEqual(headers?["authorization"], "Bearer \(Harness.config.apiKey)")
    XCTAssertNotNil(headers?["x-adto-signature"])
  }

  func testWhatTheAppDoesNotSetIsNotSent() async throws {
    await h.start()
    _ = try await create(AdtoLinkRequest(slug: "spring"))
    var empty = AdtoLinkRequest(slug: "summer")
    empty.metadata = [:]
    empty.label = ""
    _ = try await create(empty)
    XCTAssertEqual(
      h.server.requests.map(\.body),
      [
        Json("{\"slug\":\"spring\",\(Self.thisApp)}"),
        Json("{\"label\":\"\",\"metadata\":{},\"slug\":\"summer\",\(Self.thisApp)}"),
      ]
    )
  }

  func testAReferralLinkThatIsNewOrWasThereBefore() async throws {
    await h.start()
    for (status, campaign, body) in [
      (201, nil, #"{"customer_id":"alice",\#(Self.thisApp)}"#),
      (200, "c", #"{"campaign":"c","customer_id":"alice",\#(Self.thisApp)}"#),
    ] {
      h.server.forgetRequests()
      h.server.reply(to: Self.referrals, .json(FakeServer.Reply.wire("link").body, status: status))
      let call = h.call { try await $0.createReferralLink(customerId: "alice", campaign: campaign) }
      await h.settle()
      let link = try await call.value()
      XCTAssertEqual(link.slug, "spring")
      XCTAssertEqual(h.server.lines, ["POST /api/v1/referral-links"])
      XCTAssertEqual(h.server.requests.first?.body, Json(body))
    }
  }

  func testANewLinkDoesNotNameTheAppWhenThePhoneDoesNotTellIt() async throws {
    for (path, call) in Self.calls.prefix(2) {
      for isSlow in [false, true] {
        try await setUp()
        await h.start()
        if isSlow { _ = h.device.hold(.appInfo) } else { h.device.values.appInfo?.bundleID = nil }
        let running = h.call(call)
        await h.settle()
        if isSlow {
          await h.advance(1_499)
          XCTAssertEqual(h.server.lines, [], path)
          await h.advance(1)
        }
        XCTAssertTrue(running.isDone)
        try await running.value()
        let body = path == Self.links ? #"{"slug":"spring"}"# : #"{"customer_id":"alice"}"#
        XCTAssertEqual(h.server.requests.map(\.body), [Json(body)], "slow: \(isSlow)")
      }
    }
  }

  /// The server refuses a link whose app has a longer one.
  func testABundleIdThatIsTooLongIsLeftOut() async throws {
    for (path, call) in Self.calls.prefix(2) {
      for (length, isSent) in [(255, true), (256, false)] {
        try await setUp()
        let bundleID = String(repeating: "a", count: length)
        h.device.values.appInfo?.bundleID = bundleID
        await h.start()
        let running = h.call(call)
        await h.settle()
        try await running.value()
        let body = h.server.requests.first?.body?.object
        XCTAssertNotNil(body, path)
        XCTAssertEqual(body?["package_name"], isSent ? .string(bundleID) : nil, "\(path) \(length)")
        XCTAssertEqual(body?["platform"], isSent ? .string("ios") : nil, "\(path) \(length)")
      }
    }
  }

  func testResolvingALinkNamesNobody() async throws {
    await h.start()
    let call = h.call { try await $0.resolveLink(username: "a/b", slug: "ä?") }
    await h.settle()
    let resolution = try await call.value()
    XCTAssertEqual(resolution.metadata, ["screen": "sale"])
    XCTAssertEqual(h.server.lines, ["GET /api/v1/resolve/a/b/ä?"])
    XCTAssertEqual(h.server.requests.first?.headers, ["user-agent": SDKVersion.identity])
    XCTAssertEqual(
      ApiCall.resolve(LinkName(username: "a/b", slug: "ä?"), origin: .app).path, "/api/v1/resolve/a%2Fb/%C3%A4%3F")
  }

  // MARK: - When

  /// They are the app's own, not reports of the SDK.
  func testTheCallsNeedNoScreenAndNoConsent() async throws {
    for start in ["on", "waiting", "no"] {
      for (path, call) in Self.calls {
        try await setUp()
        await h.start(enabled: start != "waiting")
        if start == "no" { try await h.adto.setEnabled(false) }
        let error = await error(call)
        XCTAssertNil(error, "\(path) \(start)")
        XCTAssertEqual(h.server.requests.map(\.path), [path], start)
        let app = h.server.requests.first?.body?.object?["package_name"]
        XCTAssertEqual(app, path.contains("resolve") ? nil : .string("app.adto.harness"), start)
      }
    }
  }

  func testANoDoesNotStopThem() async throws {
    for (path, call) in Self.calls {
      for moment in ["before it starts", "before it leaves", "before the answer"] {
        try await setUp()
        await h.start()
        let hold =
          switch moment {
          case "before it starts": h.server.holdStart(of: path)
          case "before it leaves": h.server.holdConnection(to: path)
          default: h.server.holdAnswers(to: path)
          }
        let running = h.call(call)
        await h.settle()
        XCTAssertFalse(running.isDone)
        try await h.adto.setEnabled(false)
        hold.release()
        await h.settle()
        XCTAssertTrue(running.isDone)
        try await running.value()
        XCTAssertEqual(h.server.requests(to: path).count, 1, "\(path) \(moment)")
      }
    }
  }

  func testBeforeTheStartTheyFail() async {
    for (_, call) in Self.calls {
      let error = await error(call)
      XCTAssertEqual(error, .configuration("Adto is not initialized"))
    }
    XCTAssertEqual(h.server.lines, [])
  }

  func testACallerThatIsCancelledIsLetGo() async throws {
    await h.start()
    _ = h.server.holdAnswers(to: Self.links)
    let task = Locked(Task<Void, any Error>?.none)
    let ended = Answer<Bool>()
    let adto = h.adto
    h.jobs.start {
      let running = Task { _ = try await adto.createLink(AdtoLinkRequest(slug: "spring")) }
      task.withLock { $0 = running }
      do { try await running.value } catch { ended.give(error is CancellationError) }
    }
    await h.settle()
    task.withLock { $0?.cancel() }
    let isCancelled = try await limited { await ended.value() }
    XCTAssertEqual(isCancelled, true)
  }

  // MARK: - Errors

  func testTheAppGetsTheReasonOfTheServer() async throws {
    for (path, call) in Self.calls {
      try await setUp()
      var config = Harness.config
      config.debugLogging = true
      await h.start(config)
      var reply = FakeServer.Reply.error(403, "insufficient_scope")
      reply.headers["retry-after"] = "2"
      h.server.reply(to: path, reply)
      let error = await error(call)
      XCTAssertEqual(error?.type, .api, path)
      XCTAssertEqual(error?.statusCode, 403)
      XCTAssertEqual(error?.code, "insufficient_scope")
      XCTAssertEqual(error?.message, "refused")
      XCTAssertEqual(error?.requestId, "r")
      XCTAssertEqual(error?.details["retry_after_ms"], 2_000)
      XCTAssertFalse((h.log.debugLines + h.log.warnings).contains { $0.contains("refused") })
      XCTAssertEqual(h.server.requests(to: path).count, 1, "not tried again")
    }
  }

  func testEveryOtherEndIsAnErrorToo() async throws {
    for (path, call) in Self.calls {
      let ends: [(FakeServer.Reply, isFromServer: Bool, AdtoError.Kind)] = [
        (.fails(.connection), true, .network), (.fails(.timeout), true, .network), (.error(500, "down"), true, .api),
        (.json("{}", status: path == Self.links ? 201 : 200), true, .unknown),
        (.json(FakeServer.Reply.wire("link").body, status: path == Self.links ? 201 : 200), false, .network),
        (.json(FakeServer.Reply.wire("link").body, status: path == Self.links ? 200 : 202), true, .api),
      ]
      for (reply, isFromServer, kind) in ends {
        try await setUp()
        await h.start()
        h.server.tellsTime = isFromServer
        h.server.reply(to: path, reply)
        let error = await error(call)
        XCTAssertEqual(error?.type, kind, "\(path) \(reply)")
        for word in ["alice", "spring", "adto.app"] { XCTAssertEqual(error?.message.contains(word), false) }
      }
    }
  }

  func testACallEndsAfterThirtySeconds() async throws {
    for (path, call) in Self.calls {
      try await setUp()
      await h.start()
      _ = h.server.holdAnswers(to: path)
      let running = h.call(call)
      await h.advance(29_999)
      XCTAssertFalse(running.isDone)
      await h.advance(1)
      do {
        try await running.value()
        XCTFail("it had no answer")
      } catch {
        XCTAssertEqual((error as? AdtoError)?.type, .network)
      }
    }
  }

  func testACallRefusedForTheClockIsSentOnceMore() async throws {
    await h.start()
    h.server.aheadMs = 5 * 3_600_000
    h.server.answer { [server = h.server] request in
      abs((request.signedAt ?? 0) * 1_000 - server.nowMs) > 1_800_000 ? .error(401, "stale_timestamp") : nil
    }
    let link = try await create(AdtoLinkRequest(slug: "spring"))
    XCTAssertEqual(link.slug, "spring")
    XCTAssertEqual(h.server.requests.count, 2)
  }

  // MARK: - Data that is too large

  /// How large a request with this data is, or nil when it is not made.
  private func size(_ metadata: [String: AdtoValue]) -> Int? {
    var request = AdtoLinkRequest(slug: "s")
    request.metadata = metadata
    return LinkBody.json(request, bundleID: "app.example").map { Json.object($0).data.count }
  }

  func testALinkThatIsTooLargeIsAnErrorAndNotSent() async {
    await h.start()
    var request = AdtoLinkRequest(slug: "spring")
    request.metadata = ["text": .string(String(repeating: "a", count: LinkBody.maxBytes))]
    let large = request
    var error = await error { try await $0.createLink(large) }
    XCTAssertEqual(error, .configuration("Failed to create link: its data is too large or nested too deep"))
    request.metadata = nil
    request.ogDescription = String(repeating: "a", count: LinkBody.maxBytes)
    let long = request
    error = await self.error { try await $0.createLink(long) }
    XCTAssertEqual(error?.type, .configuration)
    XCTAssertEqual(h.server.lines, [])
  }

  /// Up to the last byte that the server takes.
  func testTheLimitIsThatOfTheWholeRequest() {
    let around = #"{"slug":"s","metadata":{"t":""},"package_name":"app.example","platform":"ios"}"#.utf8.count
    let room = LinkBody.maxBytes - around
    XCTAssertEqual(size(["t": .string(String(repeating: "a", count: room))]), LinkBody.maxBytes)
    XCTAssertNil(size(["t": .string(String(repeating: "a", count: room + 1))]))
    // Longer as JSON than in the memory of the app.
    XCTAssertNil(size(["t": .string(String(repeating: "\u{1}", count: room / 2))]))
  }

  /// A few lists that each have the one before many times: 10 to the power of 30 values.
  func testAListThatIsInItselfManyTimesEndsAtTheLimit() {
    for leaf in [AdtoValue.int(1), .array([]), .object([:]), .double(.nan), .string("")] {
      var (list, object) = (leaf, leaf)
      for _ in 0..<30 {
        list = .array(Array(repeating: list, count: 10))
        object = .object(Dictionary(uniqueKeysWithValues: (0..<10).map { ("\($0)", object) }))
      }
      XCTAssertNil(size(["a": list]))
      XCTAssertNil(size(["a": object]))
    }
  }

  /// The copy itself has to end: the text of all of it could fill the memory.
  func testDatesAndTheOtherFieldsCountBeforeAnyTextIsMade() {
    var request = AdtoLinkRequest(slug: "s")
    let count = LinkBody.maxBytes / 27
    request.metadata = ["days": .array(Array(repeating: .date(IsoTime.date(ms: 0)), count: count - 10))]
    XCTAssertNoThrow(try LinkBody.copy(request, bundleID: nil))
    request.metadata = ["days": .array(Array(repeating: .date(IsoTime.date(ms: 0)), count: count + 1))]
    XCTAssertThrowsError(try LinkBody.copy(request, bundleID: nil))

    let half = String(repeating: "a", count: LinkBody.maxBytes / 2)
    request.metadata = ["text": .string(half)]
    XCTAssertNoThrow(try LinkBody.copy(request, bundleID: nil))
    request.ogDescription = half
    XCTAssertThrowsError(try LinkBody.copy(request, bundleID: nil))
  }

  func testDataThatIsNestedTooDeepIsAnErrorAndNotCut() {
    func nested(_ count: Int) -> [String: AdtoValue] {
      ["a": (0..<count).reduce(.int(1)) { value, _ in .array([value]) }]
    }
    XCTAssertNotNil(size(nested(LinkBody.maxDepth - 1)))
    XCTAssertNil(size(nested(LinkBody.maxDepth)))
    XCTAssertNil(size(nested(10_000)))
    // A long list is no reason: only the size counts.
    XCTAssertEqual(size(["a": .array(Array(repeating: 1, count: 100_000))]) ?? 0 > 200_000, true)
  }
}
