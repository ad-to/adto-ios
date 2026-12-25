import Foundation
import XCTest

@testable import AdtoSDK

/// How the calls of the SDK go out and come back.
final class ApiClientTests: XCTestCase {
  private static let link = ApiCall(
    method: .post, path: "/api/v1/links", body: { _ in ["slug": .string("spring")] }, origin: .app)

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

  /// The server makes the signature from the bytes that arrive, so they must be
  /// the ones that were signed: the same keys in the same order, once.
  func testTheSignedBytesAreTheSentOnes() async throws {
    let h = Harness()
    h.server.aheadMs = 3 * 3_600_000
    h.server.answer { [server = h.server] _ in server.requests.count == 1 ? .error(401, "stale_timestamp") : nil }
    await h.start()
    let body: JsonObject = [
      "z": .string("é 🎁 / \"\n"), "a": .double(0.1), "list": .array([.null, .int(1)]),
      "more": .object(["b": .bool(true), "a": .int(2)]),
    ]
    let call = json(h, ApiCall(method: .post, path: "/api/v1/links", body: { _ in body }, origin: .app))
    await h.settle()
    _ = try await call.value()
    XCTAssertEqual(h.server.requests.count, 2, "and once more on the server's time")
    for request in h.server.requests {
      XCTAssertEqual(request.bytes, Json.object(body).data)
      let time = try XCTUnwrap(request.signedAt)
      let signature = Signature.headers(apiKey: Harness.config.apiKey, body: request.bytes, timeMs: time * 1_000)
      XCTAssertEqual(request.headers["x-adto-signature"], signature.last?.value)
    }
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

  /// An answer with the server's id is AdTo's. One without is from something in
  /// between.
  func testAnAnswerThatCannotBeRead() async {
    let h = Harness()
    h.server.reply(to: "/api/v1/links", .json("<html>Sign in to the Wi-Fi</html>", status: 201))
    await h.start()
    let call = Self.link
    func error() async -> AdtoError? {
      let client = ApiClient(h.line)
      let sent = h.call { _ in try await client.model(call, accepts: [201], failure: "Failed") { AdtoLink($0) } }
      await h.settle()
      do {
        _ = try await sent.value()
        return nil
      } catch {
        return error as? AdtoError
      }
    }
    var unreadable = await error()
    XCTAssertEqual(
      unreadable,
      AdtoError(type: .unknown, message: "Failed: the answer could not be read", statusCode: 201, requestId: "r-1"))
    // JSON, but no link.
    h.server.reply(to: "/api/v1/links", .json("{}", status: 201))
    unreadable = await error()
    XCTAssertEqual(unreadable?.type, .unknown)
    XCTAssertEqual(unreadable?.requestId, "r-2")

    h.server.tellsTime = false
    let link = FakeServer.Reply.wire("link").body
    for body in ["<html>Sign in to the Wi-Fi</html>", "[]", "", link] {
      h.server.reply(to: "/api/v1/links", .json(body, status: 201))
      unreadable = await error()
      XCTAssertEqual(unreadable, .network("Failed: the answer is not from AdTo"), body)
    }
  }

  func testAnAnswerWithoutABody() async throws {
    let h = Harness()
    h.server.reply(to: "/api/v1/links", .json(""))
    await h.start()
    let call = json(h, Self.link)
    await h.settle()
    let answer = try await call.value()
    XCTAssertEqual(answer, .null)

    // From something in between, which says nothing about the call.
    h.server.tellsTime = false
    let lost = json(h, Self.link)
    await h.settle()
    do {
      _ = try await lost.value()
      XCTFail("taken as an answer of AdTo")
    } catch {
      XCTAssertEqual(error as? AdtoError, .network("Failed to create link: the answer is not from AdTo"))
    }
  }

  func testTheKindOfAnErrorInALog() {
    XCTAssertEqual("\(AdtoError.network("No answer").type)", "network")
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

  /// The same on the real thread pool, again and again: some reports and one
  /// opt-out begin at the same moment.
  func testNothingLeavesOnceAnOptOutHasReturned() async throws {
    let wire = Wire()
    let time = FakeTime()
    let line = AdtoLine(
      seams: Seams(
        clock: time, scheduler: time, jobs: SystemJobs(), transport: wire, files: FakeDisk(), device: FakeDevice(),
        log: FakeLog()))
    let adto = Adto(line: line)
    adto.initialize(Harness.config)
    line.post { $0.core.screenShown() }
    let client = ApiClient(line)
    try await limited(seconds: 60) {
      for _ in 0..<500 {
        try await adto.setEnabled(true)
        let generation = await line.run { $0.core.generation }
        await withTaskGroup(of: Void.self) { group in
          for _ in 0..<6 {
            group.addTask {
              _ = try? await client.send(
                ApiCall(method: .post, path: "/api/v1/events", origin: .sdk(generation: generation)))
            }
          }
          group.addTask {
            try? await adto.setEnabled(false)
            wire.seen.withLock { $0.isOff = true }
          }
        }
        wire.seen.withLock { $0.isOff = false }
      }
    }
    XCTAssertGreaterThan(wire.seen.withLock { $0.refused }, 0, "they never met")
    XCTAssertEqual(wire.seen.withLock { $0.sentWhileOff }, 0)
  }

  /// Writes down in one order what left and when an opt-out had returned.
  private final class Wire: HttpTransport {
    let seen = Locked((isOff: false, sent: 0, sentWhileOff: 0, refused: 0))

    func send(_ request: HttpRequest, permit: SendPermit?) async throws(TransportException) -> HttpResponse? {
      // Lets other threads in between the step on the line and the start.
      for _ in 0..<5 { await Task.yield() }
      let begins = seen.withLock { seen in
        guard permit?.begin(withdraw: {}) ?? true else {
          seen.refused += 1
          return false
        }
        seen.sent += 1
        if seen.isOff { seen.sentWhileOff += 1 }
        return true
      }
      return begins ? HttpResponse(status: 200, headers: [:], body: Data("{}".utf8)) : nil
    }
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
    method: .post, path: "/api/v1/app-opens", body: { _ in ["slug": .string("s")] }, origin: .sdk(generation: 0))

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

  /// The install can be registered between the two requests.
  func testTheBodyIsMadeForEachRequest() async throws {
    let h = Harness()
    h.server.aheadMs = Self.gapMs
    refuseOutsideTheWindow(h)
    await h.start()
    let answers = h.server.holdAnswers(to: "/api/v1/links")
    let client = ApiClient(h.line)
    let call = h.call { _ in
      try await client.send(
        ApiCall(method: .post, path: "/api/v1/links", body: { ["install_id": Json($0.state.installID)] }, origin: .app))
    }
    await h.settle()
    await h.core { $0.state.setInstallID("install-1") }
    answers.release()
    await h.settle()
    _ = try await call.value()
    XCTAssertEqual(h.server.requests.map(\.body), [.object([:]), .object(["install_id": .string("install-1")])])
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
    XCTAssertNil(status, "not sent: a 401 would look like a wrong key")
    XCTAssertEqual(h.server.requests.count, 1)
  }

  /// The question is asked again for the second request: what the report is about can
  /// be gone by then.
  func testAReportThatNobodyWantsAnyMoreIsNotSent() async throws {
    let h = Harness()
    h.server.aheadMs = Self.gapMs
    refuseOutsideTheWindow(h)
    await h.start()
    await h.core { $0.state.setInstallID("one") }
    let answers = h.server.holdAnswers(to: "/api/v1/app-opens")
    var call = Self.open
    call.isWanted = { $0.installID == "one" }
    let client = ApiClient(h.line)
    let sent = h.call { [call] _ in try await client.send(call)?.status }
    await h.settle()
    XCTAssertEqual(h.server.requests.count, 1)
    await h.core { $0.state.setInstallID("two") }
    answers.release()
    await h.settle()
    let status = try await sent.value()
    XCTAssertNil(status)
    XCTAssertEqual(h.server.requests.count, 1)
    let second = try await send(h, call)
    XCTAssertNil(second)
    XCTAssertEqual(h.server.requests.count, 1)
    let permits = await h.core { $0.openPermits }
    XCTAssertEqual(permits, 0)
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
