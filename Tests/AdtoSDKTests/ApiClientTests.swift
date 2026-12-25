import Foundation
import XCTest

@testable import AdtoSDK

/// How the calls of the SDK go out and come back.
final class ApiClientTests: XCTestCase {
  private static let link = ApiCall(
    method: .post, path: "/api/v1/links", body: ["slug": .string("spring")], origin: .app)

  private func json(_ h: Harness, _ call: ApiCall, accepts: Set<Int> = [200]) -> Harness.Call<Json?> {
    let client = ApiClient(h.line)
    return h.call { _ in try await client.json(call, accepts: accepts, failure: "Failed to create link") }
  }

  private func error(_ h: Harness, _ call: ApiCall) async -> AdtoError? {
    let call = json(h, call)
    await h.settle()
    do {
      _ = try await call.value()
      return nil
    } catch {
      return error as? AdtoError
    }
  }

  // MARK: - What is sent

  func testASignedCall() async throws {
    let h = Harness()
    h.server.reply(to: "/api/v1/links", .json(#"{"slug":"spring"}"#, status: 201))
    await h.start()
    let call = json(h, Self.link, accepts: [201])
    await h.settle()
    let answer = try await call.value()
    XCTAssertEqual(answer?.object?["slug"], .string("spring"))
    let request = try XCTUnwrap(h.server.requests.first)
    let signature = Signature.headers(
      apiKey: Harness.config.apiKey, body: Data(#"{"slug":"spring"}"#.utf8), timeMs: h.time.wallMs())
    XCTAssertEqual(
      request.headers,
      [
        "content-type": "application/json",
        "authorization": "Bearer \(Harness.config.apiKey)",
        "x-adto-sdk": SDKVersion.identity,
        "x-adto-timestamp": signature[0].value,
        "x-adto-signature": signature[1].value,
        "user-agent": SDKVersion.identity,
      ])
    XCTAssertEqual(request.line, "POST /api/v1/links")
  }

  /// Anyone may read where a link leads, so nothing says who asks.
  func testAnUnsignedCall() async throws {
    let h = Harness()
    await h.start()
    let call = json(h, ApiCall(method: .get, path: "/api/v1/resolve/bob/launch", origin: .app, isSigned: false))
    await h.settle()
    _ = try await call.value()
    XCTAssertEqual(h.server.requests.first?.headers, ["user-agent": SDKVersion.identity])
  }

  func testAnAnswerWithoutABody() async throws {
    let h = Harness()
    h.server.reply(to: "/api/v1/links", .json(""), .json("<html>Sign in to the Wi-Fi</html>"))
    await h.start()
    let call = json(h, Self.link)
    await h.settle()
    let answer = try await call.value()
    XCTAssertEqual(answer, .null)
    let page = await error(h, Self.link)
    XCTAssertEqual(page?.type, .unknown)
    XCTAssertEqual(page?.message, "Failed to create link: the answer could not be read")
  }

  // MARK: - Consent

  func testAReportIsNotSentWhenCollectionIsOff() async throws {
    let h = Harness()
    await h.start()
    let old = await h.core { $0.generation }
    try await h.adto.setEnabled(false)
    let ping = ApiCall(method: .post, path: "/api/v1/device-ping", origin: .sdk(generation: old))
    let report = json(h, ping)
    // The app's own calls go on.
    let own = json(h, Self.link)
    await h.settle()
    let nothing = try await report.value()
    XCTAssertNil(nothing)
    _ = try await own.value()
    XCTAssertEqual(h.server.lines, ["POST /api/v1/links"])
  }

  func testANoStopsAReportThatIsAboutToStart() async throws {
    let h = Harness()
    await h.start()
    let generation = await h.core { $0.generation }
    let start = h.server.holdStart(of: "/api/v1/clicks")
    let report = json(h, ApiCall(method: .post, path: "/api/v1/clicks", origin: .sdk(generation: generation)))
    await h.settle()
    try await h.adto.setEnabled(false)
    start.release()
    await h.settle()
    let nothing = try await report.value()
    XCTAssertNil(nothing)
    XCTAssertEqual(h.server.lines, [])
    let permits = await h.core { $0.openPermits }
    XCTAssertEqual(permits, 0)
  }

  func testPermitsAreGivenBack() async throws {
    let h = Harness()
    h.server.reply(to: "/api/v1/clicks", .json("{}"), .fails(.dns), .error(500, "down"))
    await h.start()
    for _ in 0..<3 {
      _ = await error(h, ApiCall(method: .post, path: "/api/v1/clicks", origin: .sdk(generation: 0)))
    }
    XCTAssertEqual(h.server.requests.count, 3)
    let permits = await h.core { $0.openPermits }
    XCTAssertEqual(permits, 0)
  }

  // MARK: - Failures

  func testTimeouts() async {
    let h = Harness()
    _ = h.server.holdAnswers(to: "/api/v1/links")
    await h.start()
    var call = Self.link
    call.timeoutMs = 1_500
    let answer = json(h, call)
    await h.advance(1_499)
    XCTAssertFalse(answer.isDone)
    await h.advance(1)
    XCTAssertTrue(answer.isDone)
    do {
      _ = try await answer.value()
      XCTFail("there was no answer")
    } catch {
      XCTAssertEqual(error as? AdtoError, .network("Failed to create link: request timed out"))
    }
  }

  func testARefusal() async {
    let h = Harness()
    h.server.reply(
      to: "/api/v1/links",
      FakeServer.Reply(
        status: 429, body: #"{"error":{"code":"rate_limited","message":"Slow down"}}"#, headers: ["retry-after": "7"]))
    await h.start()
    let refusal = await error(h, Self.link)
    XCTAssertEqual(
      refusal,
      AdtoError(
        type: .api, message: "Slow down", statusCode: 429, code: "rate_limited", requestId: "r-1",
        details: ["code": "rate_limited", "message": "Slow down", "retry_after_ms": 7_000]))
  }
}

/// A phone without a connection.
final class NetworkErrorTests: XCTestCase {
  func testTheErrorNamesNeitherTheAddressNorTheDeviceID() async throws {
    let h = Harness()
    let id = "a1b2c3d4e5f60718"
    h.server.reply(to: "/api/v1/attribution", FakeServer.Reply(failure: TransportException(URLError(.cannotFindHost))))
    await h.start()
    let client = ApiClient(h.line)
    let read = h.call { _ in
      try await client.json(
        ApiCall(method: .get, path: "/api/v1/attribution?device_id=\(id)", origin: .sdk(generation: 0)),
        failure: "Failed to fetch attribution")
    }
    await h.settle()
    XCTAssertEqual(h.server.requests.first?.query, ["device_id": id])
    do {
      _ = try await read.value()
      XCTFail("there is no connection")
    } catch let error as AdtoError {
      XCTAssertEqual(error.type, .network)
      XCTAssertEqual(error.message, "Network error: the host was not found (NSURLErrorDomain -1003)")
      for text in [error.message, "\(error)", error.localizedDescription] {
        XCTAssertFalse(text.contains(id) || text.contains("device_id"), text)
      }
    }
  }
}

/// A phone whose clock is wrong.
final class ClockTests: XCTestCase {
  private static let gapMs: Int64 = 3 * 3_600_000
  /// The server takes a request that is this much off.
  private static let windowS: Int64 = 30 * 60
  private static let open = ApiCall(
    method: .post, path: "/api/v1/app-opens", body: ["slug": .string("s")], origin: .sdk(generation: 0))

  private func send(_ h: Harness, _ call: ApiCall = ClockTests.open) async throws -> Int? {
    let client = ApiClient(h.line)
    let sent = h.call { _ in try await client.send(call)?.status }
    await h.settle()
    return try await sent.value()
  }

  /// How far each request was signed from the server's time.
  private func skews(_ h: Harness) -> [Int64] {
    h.server.requests.map { ($0.signedAt ?? 0) - ($0.sentAtMs + h.server.aheadMs) / 1000 }
  }

  /// Answers as the server does: a request outside the window is refused.
  private func refuseOutsideTheWindow(_ h: Harness) {
    h.server.answer { [server = h.server] request in
      let skew = (request.signedAt ?? 0) - server.nowMs / 1000
      return abs(skew) > Self.windowS ? .error(401, "stale_timestamp") : nil
    }
  }

  func testCallsAreSignedOnTheServersClockOnceAnAnswerToldIt() async throws {
    for gap in [Self.gapMs, -Self.gapMs] {
      let h = Harness()
      h.server.aheadMs = gap
      await h.start()
      for _ in 0..<3 { _ = try await send(h) }
      XCTAssertEqual(skews(h), [-gap / 1000, 0, 0])
    }
  }

  func testWithoutTheServersTimeCallsStayOnThePhonesClock() async throws {
    let h = Harness()
    h.server.aheadMs = Self.gapMs
    h.server.tellsTime = false
    await h.start()
    for _ in 0..<2 { _ = try await send(h) }
    XCTAssertEqual(skews(h), [-Self.gapMs / 1000, -Self.gapMs / 1000])
  }

  func testAPhoneUnderAMinuteOffKeepsItsOwnClock() async throws {
    let h = Harness()
    h.server.aheadMs = 30_000
    await h.start()
    for _ in 0..<2 { _ = try await send(h) }
    XCTAssertEqual(skews(h), [-30, -30])
  }

  func testACallRefusedForItsTimeIsSentOnceMore() async throws {
    let h = Harness()
    h.server.aheadMs = Self.gapMs
    refuseOutsideTheWindow(h)
    await h.start()
    let status = try await send(h)
    XCTAssertEqual(status, 200)
    XCTAssertEqual(skews(h), [-Self.gapMs / 1000, 0])
    XCTAssertEqual(h.server.requests.first?.body, h.server.requests.last?.body)
    // The next one is right at once.
    _ = try await send(h)
    XCTAssertEqual(h.server.requests.count, 3)
  }

  func testItIsSentOnlyOnceMore() async throws {
    let h = Harness()
    h.server.aheadMs = Self.gapMs
    h.server.answer { _ in .error(401, "stale_timestamp") }
    await h.start()
    let status = try await send(h)
    XCTAssertEqual(status, 401)
    XCTAssertEqual(h.server.requests.count, 2)
    // The second refusal told nothing new, so the next call is not repeated.
    _ = try await send(h)
    XCTAssertEqual(h.server.requests.count, 3)
  }

  func testOtherRefusalsAreNotSentAgain() async throws {
    let h = Harness()
    h.server.aheadMs = Self.gapMs
    h.server.answer { _ in .error(401, "invalid_signature") }
    await h.start()
    let status = try await send(h)
    XCTAssertEqual(status, 401)
    XCTAssertEqual(h.server.requests.count, 1)
  }

  func testEventsAndUnsignedCallsAreNotSentAgain() async throws {
    let h = Harness()
    h.server.aheadMs = Self.gapMs
    h.server.answer { _ in .error(401, "stale_timestamp") }
    await h.start()
    var events = Self.open
    events.isSentAgain = false
    _ = try await send(h, events)
    XCTAssertEqual(h.server.requests.count, 1)
    h.server.aheadMs = 0
    _ = try await send(h, ApiCall(method: .get, path: "/api/v1/resolve/a/b", origin: .app, isSigned: false))
    XCTAssertEqual(h.server.requests.count, 2)
  }

  func testARefusedReportIsNotSentAgainOnceCollectionIsOff() async throws {
    let h = Harness()
    h.server.aheadMs = Self.gapMs
    refuseOutsideTheWindow(h)
    await h.start()
    let answers = h.server.holdAnswers(to: "/api/v1/app-opens")
    let client = ApiClient(h.line)
    let sent = h.call { _ in try await client.send(Self.open)?.status }
    await h.settle()
    try await h.adto.setEnabled(false)
    answers.release()
    await h.settle()
    let status = try await sent.value()
    XCTAssertEqual(status, 401)
    XCTAssertEqual(h.server.requests.count, 1)
  }

  /// Both requests together have the time of one call.
  func testNothingIsSentAfterTheCallerGaveUp() async throws {
    let h = Harness()
    h.server.aheadMs = Self.gapMs
    h.server.answer { request in
      var reply = FakeServer.Reply.error(401, "stale_timestamp")
      reply.delayMs = 700
      return reply
    }
    await h.start()
    var call = Self.open
    call.timeoutMs = 1_000
    let client = ApiClient(h.line)
    let sent = h.call { [call] _ in try await client.send(call)?.status }
    await h.advance(999)
    XCTAssertEqual(h.server.requests.count, 2)
    XCTAssertFalse(sent.isDone)
    await h.advance(1)
    do {
      _ = try await sent.value()
      XCTFail("the time was over")
    } catch {
      XCTAssertEqual((error as? TransportException)?.kind, .timeout)
    }
  }
}
