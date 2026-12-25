import Foundation
import XCTest

@testable import AdtoSDK

/// The real transport against a real server on this machine. A stand-in inside
/// `URLSession` (`URLProtocol`) would leave out what matters here: sign-in
/// headers, redirects, slow answers and the end of a connection are the work of
/// the system below it.
final class UrlSessionTransportTests: XCTestCase {
  // MARK: - One request, one answer

  func testARequestAndItsAnswer() async throws {
    let server = try await LocalServer { _, _ in
      .http("201 Created", ["X-Request-Id: r-1", "DATE: Fri, 25 Dec 2026 12:00:00 GMT"], #"{"ok":"é"}"#)
    }
    let permit = SendPermit()
    let response = try await UrlSessionTransport().send(
      request("\(server.url)/api/v1/links?a=b+c%26", method: "POST", body: #"{"slug":"é"}"#), permit: permit)
    XCTAssertEqual(response?.status, 201)
    XCTAssertEqual(response?.body, Data(#"{"ok":"é"}"#.utf8))
    XCTAssertEqual(response?.headers["x-request-id"], "r-1")
    XCTAssertEqual(response?.headers["date"], "Fri, 25 Dec 2026 12:00:00 GMT")
    XCTAssertFalse(permit.isOpen, "the permit was used")

    let seen = try XCTUnwrap(server.requests.first)
    XCTAssertEqual(server.requests.count, 1)
    XCTAssertEqual(seen.line, "POST /api/v1/links?a=b+c%26")
    XCTAssertEqual(seen.body, Data(#"{"slug":"é"}"#.utf8))
    XCTAssertEqual(seen.headers["authorization"], "Bearer key")
    XCTAssertEqual(seen.headers["user-agent"], "adto-ios/1")
    // Not the languages of the user.
    XCTAssertEqual(seen.headers["accept-language"], "*")
    XCTAssertNil(seen.headers["cookie"])
  }

  func testNothingIsKeptFromOneRequestToTheNext() async throws {
    let server = try await LocalServer { _, number in
      .http("200 OK", ["Set-Cookie: a=b; Max-Age=1000", "Cache-Control: max-age=1000", "ETag: \"1\""], "\(number)")
    }
    let transport = UrlSessionTransport()
    var bodies: [String] = []
    for _ in 0..<2 {
      let response = try await transport.send(request("\(server.url)/a"), permit: nil)
      bodies.append(String(decoding: response?.body ?? Data(), as: UTF8.self))
    }
    XCTAssertEqual(bodies, ["1", "2"])
    XCTAssertNil(server.requests.last?.headers["cookie"])
    XCTAssertNil(server.requests.last?.headers["if-none-match"])
  }

  func testARedirectIsAnAnswerAndIsNotFollowed() async throws {
    let server = try await LocalServer { _, _ in .http("302 Found", ["Location: /elsewhere"], "moved") }
    let response = try await UrlSessionTransport().send(request("\(server.url)/a"), permit: nil)
    XCTAssertEqual(response?.status, 302)
    XCTAssertEqual(response?.headers["location"], "/elsewhere")
    XCTAssertEqual(server.requests.map(\.line), ["GET /a"])
  }

  /// The rest of a page that is far too large is not read into memory.
  func testAnAnswerThatIsTooLarge() async throws {
    let limit = UrlSessionTransport.maxAnswerBytes
    let most = String(repeating: "x", count: limit)
    let replies: [LocalServer.Reply] = [
      .http("200 OK", [], most),
      .http("200 OK", [], most + "x"),
      // Doesn't say how long it is.
      .bytes("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n" + most + "x"),
      .http("200 OK", [], "small"),
    ]
    let server = try await LocalServer { _, number in replies[number - 1] }
    let transport = UrlSessionTransport()
    var sizes: [Int?] = []
    for _ in replies {
      let result = await outcome(request("\(server.url)/a"), transport)
      sizes.append(try? result.get()?.body.count)
      if case .failure(let error) = result {
        XCTAssertEqual(error, TransportException(kind: .connection, text: "the answer is too large"))
      }
    }
    XCTAssertEqual(sizes, [limit, nil, nil, 5])
  }

  // MARK: - 401

  func testARefusalKeepsItsBody() async throws {
    for headers in [[], ["WWW-Authenticate: Bearer realm=\"x\""]] {
      let server = try await LocalServer { _, _ in .http("401 Unauthorized", headers, "why") }
      let response = try await UrlSessionTransport().send(
        request("\(server.url)/a", method: "POST", body: "{}"), permit: nil)
      XCTAssertEqual(response?.status, 401)
      XCTAssertEqual(response?.body, Data("why".utf8))
      XCTAssertEqual(server.requests.count, 1)
    }
  }

  /// The system would send it a second time by itself.
  func testARefusalThatAsksForAPasswordIsOneRequest() async throws {
    for header in ["Basic realm=\"x\"", "Digest realm=\"x\", nonce=\"y\""] {
      let server = try await LocalServer { _, _ in
        .http("401 Unauthorized", ["WWW-Authenticate: \(header)", "x-request-id: r"], "why")
      }
      let transport = UrlSessionTransport()
      let response = try await transport.send(request("\(server.url)/a", method: "POST", body: "{}"), permit: nil)
      XCTAssertEqual(response?.status, 401, header)
      XCTAssertEqual(response?.headers["x-request-id"], "r", header)
      _ = try await transport.send(request("\(server.url)/b"), permit: nil)
      XCTAssertEqual(server.requests.map(\.line), ["POST /a", "GET /b"], header)
    }
  }

  /// With everything real but the phone: the refusal tells the time, and the
  /// same call goes out once more on it.
  func testARefusalCorrectsTheClock() async throws {
    let aheadMs: Int64 = 3 * 3_600_000
    let server = try await LocalServer { _, number in
      let date = "Date: \(HttpDateText.text(ms: SystemClock().wallMs() + aheadMs))"
      return number == 1
        ? .http("401 Unauthorized", [date, "x-request-id: r"], #"{"error":{"code":"stale_timestamp"}}"#)
        : .http("200 OK", [date, "x-request-id: r"], #"{"ok":true}"#)
    }
    let line = AdtoLine(
      seams: Seams(
        clock: SystemClock(), scheduler: SystemScheduler(), jobs: SystemJobs(), transport: UrlSessionTransport(),
        files: FakeDisk(), device: FakeDevice(), log: FakeLog()))
    var config = AdtoConfig(apiKey: "key")
    config.baseUrl = server.url
    Adto(line: line).initialize(config)
    let call = ApiCall(
      method: .post, path: "/api/v1/app-opens", body: { _ in ["slug": .string("s")] }, origin: .sdk(generation: 0))
    // The start is in the queue, and a job does not wait for the queue.
    _ = await result(on: line) { $0.core.isEnabled }
    let json = try await ApiClient(line).json(call, failure: "Failed")
    XCTAssertEqual(json, .object(["ok": .bool(true)]))

    let times = server.requests.compactMap { $0.headers["x-adto-timestamp"].flatMap { Int64($0) } }
    XCTAssertEqual(times.count, 2)
    XCTAssertEqual(Double((times.last ?? 0) - (times.first ?? 0)), Double(aheadMs / 1000), accuracy: 5)
    for request in server.requests {
      let time = try XCTUnwrap(request.headers["x-adto-timestamp"].flatMap { Int64($0) })
      let signature = Signature.headers(apiKey: "key", body: request.body, timeMs: time * 1000)[1].value
      XCTAssertEqual(request.headers["x-adto-signature"], signature, "of the bytes that arrived")
    }
  }

  // MARK: - No answer

  func testAServerThatSaysNothing() async throws {
    let server = try await LocalServer { _, _ in .silence }
    let began = SystemClock().monoMs()
    let error = await failure(request("\(server.url)/a", timeoutMs: 300))
    // The system has the same limit and can be first, with its own text.
    XCTAssertEqual(error?.kind, .timeout)
    XCTAssertTrue((300..<5_000).contains(SystemClock().monoMs() - began))
    XCTAssertEqual(server.requests.count, 1)
  }

  /// The time limit of the system starts again with every byte.
  func testAnAnswerThatNeverEnds() async throws {
    let server = try await LocalServer { _, _ in .drip }
    let began = SystemClock().monoMs()
    let error = await failure(request("\(server.url)/a", timeoutMs: 500))
    XCTAssertEqual(error, .timedOut)
    XCTAssertTrue((500..<5_000).contains(SystemClock().monoMs() - began))
    try await until { server.closed == 1 }
  }

  func testNobodyThere() async throws {
    let server = try await LocalServer { _, _ in .silence }
    let url = server.url
    server.stop()
    try await until { await failure(request("\(url)/a", timeoutMs: 2_000))?.text.contains("-1004") == true }
    let error = await failure(request("\(url)/a"))
    XCTAssertEqual(error?.kind, .connection)
  }

  func testAServerWithoutTLS() async throws {
    let server = try await LocalServer { _, _ in .http("400 Bad Request") }
    let error = await failure(request("https://127.0.0.1:\(server.port)/a?device_id=a1b2c3d4", timeoutMs: 5_000))
    XCTAssertEqual(error?.kind, .tls)
    XCTAssertEqual(error?.text.contains("a1b2c3d4"), false)
  }

  func testAnAddressThatIsNone() async {
    for url in ["", "/api/v1/links", "https://", "nonsense"] {
      let error = await failure(request(url))
      XCTAssertEqual(error?.kind, .connection, url)
    }
  }

  // MARK: - Not sent, or not to the end

  func testARevokedPermitSendsNothing() async throws {
    let server = try await LocalServer { _, _ in .http("200 OK") }
    let permit = SendPermit()
    permit.revoke()
    let transport = UrlSessionTransport()
    let response = try await transport.send(request("\(server.url)/a"), permit: permit)
    XCTAssertNil(response)
    // A later one arrives, so an earlier one would have too.
    _ = try await transport.send(request("\(server.url)/b"), permit: SendPermit())
    XCTAssertEqual(server.requests.map(\.line), ["GET /b"])
    XCTAssertEqual(server.connections, 1)
  }

  /// On a slow network a request can wait for seconds until it is connected. A no
  /// in that time stops it, and it counts as not sent.
  func testANoStopsARequestThatIsStillConnecting() async throws {
    for (method, body) in [("POST", "{}"), ("GET", nil)] {
      let server = try LateServer()
      let transport = UrlSessionTransport()
      let permit = SendPermit()
      let sent = Task { [request = request("\(server.url)/a", method: method, body: body)] in
        try await transport.send(request, permit: permit)
      }
      try await until { !permit.isOpen }
      // Long enough for the system to look for a connection.
      try await Task.sleep(nanoseconds: 200_000_000)
      permit.revoke()
      let response = try await limited(seconds: 5) { try await sent.value }
      XCTAssertNil(response, method)

      // A later one gets through, so an earlier one would have too.
      server.open()
      let later = try await limited { try await transport.send(request("\(server.url)/b"), permit: SendPermit()) }
      XCTAssertEqual(later?.status, 200)
      XCTAssertEqual(server.requests, ["GET /b HTTP/1.1"], method)
    }
  }

  func testARequestThatConnectsLateIsStillSent() async throws {
    let server = try LateServer()
    let permit = SendPermit()
    let sent = Task { [request = request("\(server.url)/a", method: "POST", body: "{}")] in
      try await UrlSessionTransport().send(request, permit: permit)
    }
    try await until { !permit.isOpen }
    server.open()
    let response = try await limited { try await sent.value }
    XCTAssertEqual(response?.status, 200)
  }

  /// The server has it and may have counted it, so its answer matters.
  func testANoLeavesARequestAloneWhoseBodyHasArrived() async throws {
    let answers = Hold()
    let server = try await LocalServer { _, _ in .later(answers, .http("200 OK", [], "counted")) }
    let permit = SendPermit()
    let sent = Task { [request = request("\(server.url)/a", method: "POST", body: "{}")] in
      try await UrlSessionTransport().send(request, permit: permit)
    }
    try await until { server.requests.count == 1 }
    // The system says a moment later that the body has left.
    try await Task.sleep(nanoseconds: 100_000_000)
    permit.revoke()
    answers.release()
    let response = try await limited { try await sent.value }
    XCTAssertEqual(response?.body, Data("counted".utf8))
  }

  /// It has no body that could be on its way, so it is stopped until the answer
  /// comes.
  func testANoStopsARequestWithoutABodyThatHasNoAnswerYet() async throws {
    let server = try await LocalServer { _, _ in .silence }
    let permit = SendPermit()
    let sent = Task { [request = request("\(server.url)/a")] in
      try await UrlSessionTransport().send(request, permit: permit)
    }
    try await until { server.requests.count == 1 }
    permit.revoke()
    let response = try await limited(seconds: 5) { try await sent.value }
    XCTAssertNil(response)
    try await until { server.closed == 1 }
  }

  /// Then the server has it, body or not.
  func testANoLeavesARequestAloneWhoseAnswerHasBegun() async throws {
    let rest = Hold()
    // Without a type the system waits for more before it passes the start on.
    let start = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 7\r\nConnection: close\r\n\r\ncou"
    let server = try await LocalServer { _, _ in .begun(rest, start: start, rest: "nted") }
    let permit = SendPermit()
    let sent = Task { [request = request("\(server.url)/a")] in
      try await UrlSessionTransport().send(request, permit: permit)
    }
    try await until { rest.waiting == 1 }
    // The start of the answer needs a moment to get here.
    try await Task.sleep(nanoseconds: 200_000_000)
    permit.revoke()
    rest.release()
    let response = try await limited { try await sent.value }
    XCTAssertEqual(response?.body, Data("counted".utf8))
  }

  func testANoAfterTheEndChangesNothing() async throws {
    let server = try await LocalServer { _, _ in .http("200 OK") }
    let permit = SendPermit()
    let response = try await UrlSessionTransport().send(request("\(server.url)/a"), permit: permit)
    permit.revoke()
    XCTAssertEqual(response?.status, 200)
  }

  func testACancelledRequestEndsAtOnce() async throws {
    let server = try await LocalServer { _, _ in .silence }
    let sent = Task { [url = server.url] in await failure(request("\(url)/a", timeoutMs: 60_000)) }
    try await until { server.requests.count == 1 }
    let began = SystemClock().monoMs()
    sent.cancel()
    let error = try await limited { await sent.value }
    XCTAssertEqual(error, .cancelled)
    XCTAssertLessThan(SystemClock().monoMs() - began, 3_000)
    try await until { server.closed == 1 }
  }

  func testACancelledTaskSendsNothing() async throws {
    let server = try await LocalServer { _, _ in .http("200 OK") }
    let permit = SendPermit()
    let sent = Task { [request = request("\(server.url)/a")] in
      while !Task.isCancelled { await Task.yield() }
      do {
        _ = try await UrlSessionTransport().send(request, permit: permit)
        return nil as TransportException?
      } catch {
        return error as? TransportException
      }
    }
    sent.cancel()
    let error = try await limited { await sent.value }
    XCTAssertEqual(error, .cancelled)
    XCTAssertTrue(permit.isOpen, "it was not used")
    XCTAssertEqual(server.connections, 0)
  }

  /// Looks again and again, for at most five seconds: here time is real.
  private func until(
    _ condition: @Sendable () async -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    for _ in 0..<500 {
      if await condition() { return }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail("this did not happen", file: file, line: line)
  }
}

private func request(
  _ url: String, method: String = "GET", body: String? = nil, timeoutMs: Int64 = 10_000
) -> HttpRequest {
  HttpRequest(
    method: method, url: url, headers: [("Authorization", "Bearer key"), ("User-Agent", "adto-ios/1")],
    body: body.map { Data($0.utf8) }, timeoutMs: timeoutMs)
}

/// `.failure` with "no end" when the transport gives no answer at all.
private func outcome(
  _ request: HttpRequest, _ transport: UrlSessionTransport
) async -> Result<HttpResponse?, TransportException> {
  let sent = Task {
    do throws(TransportException) {
      return Result<HttpResponse?, TransportException>.success(try await transport.send(request, permit: nil))
    } catch {
      return .failure(error)
    }
  }
  return await withTaskCancellationHandler {
    (try? await limited(seconds: 20) { await sent.value })
      ?? .failure(TransportException(kind: .connection, text: "no end"))
  } onCancel: {
    sent.cancel()
  }
}

private func failure(_ request: HttpRequest) async -> TransportException? {
  if case .failure(let error) = await outcome(request, UrlSessionTransport()) { return error }
  return nil
}
