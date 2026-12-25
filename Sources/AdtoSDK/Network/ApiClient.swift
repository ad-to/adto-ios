import Foundation

/// One call of the AdTo API.
struct ApiCall: Sendable {
  enum Method: String, Sendable {
    case get = "GET"
    case post = "POST"
  }

  /// Who wants it.
  enum Origin: Sendable, Equatable {
    /// The app asked for it itself, such as for a new link. Needs no consent.
    case app
    /// A report of the SDK, from the consent generation in which it began. It is
    /// sent only while that generation may send.
    case sdk(generation: Int)
  }

  static let timeoutMs: Int64 = 30_000

  var method: Method
  /// From `/api/v1` on, with the query. `UrlText` encodes its values.
  var path: String
  /// Made on the line, in the step that signs it, and once more for a second
  /// request. So what it says about the install or the customer is true when it
  /// leaves.
  var body: (@Sendable (Core) -> JsonObject)?
  var origin: Origin
  /// For the whole call, a second request after a clock refusal included.
  var timeoutMs = ApiCall.timeoutMs
  /// False only for what anyone may read. Then nothing says who asks.
  var isSigned = true
  /// Whether a request that the server refused for its time is sent once more.
  /// Not for events: they carry times too, and their queue sends them again.
  var isSentAgain = true
  /// Asked on the line, in the step that signs it, for a report that something other
  /// than a no can make pointless.
  var isWanted: @Sendable (Core) -> Bool = { _ in true }
}

/// Sends calls from a job. Consent, signature and server clock belong to the
/// line, so each request is made there, in one step with its permit.
struct ApiClient: Sendable {
  private let line: AdtoLine

  init(_ line: AdtoLine) {
    self.line = line
  }

  /// The server's answer, whatever its status is.
  ///
  /// - Returns: nil when consent no longer allowed the call, or nobody wants it any
  ///   more. Then nothing was sent, or only a request that the server refused for its
  ///   time.
  func send(_ call: ApiCall) async throws(TransportException) -> HttpResponse? {
    let clock = line.seams.clock
    let endMs = clock.monoMs() + call.timeoutMs
    guard let first = try await attempt(call, timeoutMs: call.timeoutMs) else { return nil }
    guard call.isSigned, call.isSentAgain, ServerClock.isRefusal(first.response) else { return first.response }
    // The server did nothing with it. Signed on the time it has just told, the
    // call can work; if it told nothing new, it would only be refused again.
    let offsetMs = await line.run { $0.core.serverClock.offsetMs }
    let leftMs = endMs - clock.monoMs()
    guard abs(offsetMs - first.offsetMs) >= ServerClock.minGapMs, leftMs > 0 else { return first.response }
    return try await attempt(call, timeoutMs: leftMs)?.response
  }

  /// The JSON of an answer with one of the statuses in `accepts`; `.null` when
  /// it has no body.
  ///
  /// - Parameter failure: what did not work, such as "Failed to create link".
  /// - Returns: nil when consent no longer allowed the call.
  func json(_ call: ApiCall, accepts: Set<Int> = [200], failure: String) async throws(AdtoError) -> Json? {
    try await answer(call, accepts: accepts, failure: failure)?.json
  }

  private func answer(
    _ call: ApiCall, accepts: Set<Int>, failure: String
  ) async throws(AdtoError) -> (response: HttpResponse, json: Json)? {
    let response: HttpResponse?
    do throws(TransportException) {
      response = try await send(call)
    } catch {
      throw .noAnswer(error, failure: failure)
    }
    guard let response else { return nil }
    guard accepts.contains(response.status) else {
      let nowMs = await line.run { $0.core.serverClock.nowMs }
      throw .refused(response, failure: failure, nowMs: nowMs)
    }
    // Without the server's id it is no answer of AdTo, whatever is in it.
    guard response.headers["x-request-id"] != nil else { throw .unreadable(response, failure: failure) }
    if response.body.isEmpty { return (response, .null) }
    guard let json = Json(response.body) else { throw .unreadable(response, failure: failure) }
    return (response, json)
  }

  /// The same for an answer that must be an object of a known shape.
  func model<Model>(
    _ call: ApiCall, accepts: Set<Int> = [200], failure: String, _ read: (JsonObject) -> Model?
  ) async throws(AdtoError) -> Model? {
    guard let answer = try await answer(call, accepts: accepts, failure: failure) else { return nil }
    guard let model = answer.json.object.flatMap(read) else { throw .unreadable(answer.response, failure: failure) }
    return model
  }

  // MARK: - One request

  fileprivate struct Prepared: Sendable {
    var request: HttpRequest
    var permit: SendPermit?
    /// The clock gap it was signed with.
    var offsetMs: Int64
  }

  private func attempt(
    _ call: ApiCall, timeoutMs: Int64
  ) async throws(TransportException) -> (response: HttpResponse, offsetMs: Int64)? {
    guard let prepared = await line.run({ $0.core.prepare(call, timeoutMs: timeoutMs) }) else { return nil }
    let result: Result<HttpResponse?, TransportException>
    do throws(TransportException) {
      result = .success(try await line.seams.transport.send(prepared.request, permit: prepared.permit))
    } catch {
      result = .failure(error)
    }
    await line.run { line in
      if let permit = prepared.permit { line.core.finished(permit) }
      if case .success(let response?) = result { line.core.serverClock.observe(response.headers) }
    }
    return try result.get().map { ($0, prepared.offsetMs) }
  }
}

extension Core {
  /// Makes and signs a request. On the line, so nothing can change between the
  /// check of consent, the signature and the permit.
  fileprivate func prepare(_ call: ApiCall, timeoutMs: Int64) -> ApiClient.Prepared? {
    guard let config, call.isWanted(self) else { return nil }
    var permit: SendPermit?
    if case .sdk(let generation) = call.origin {
      permit = self.permit(for: generation)
      if permit == nil { return nil }
    }
    let body = call.body.map { Json.object($0(self)).data }
    var headers: [(name: String, value: String)] = []
    if body != nil { headers.append(("Content-Type", "application/json")) }
    if call.isSigned {
      headers.append(("Authorization", "Bearer \(config.apiKey)"))
      headers.append(("x-adto-sdk", identity))
      headers += Signature.headers(apiKey: config.apiKey, body: body, timeMs: serverClock.nowMs)
    }
    headers.append(("User-Agent", SDKVersion.identity))
    return ApiClient.Prepared(
      request: HttpRequest(
        method: call.method.rawValue, url: config.effectiveBaseUrl + call.path, headers: headers, body: body,
        timeoutMs: timeoutMs),
      permit: permit, offsetMs: serverClock.offsetMs)
  }
}

// MARK: - Errors for the app

extension AdtoError {
  static func noAnswer(_ error: TransportException, failure: String) -> AdtoError {
    error.kind == .timeout ? .network("\(failure): request timed out") : .network("Network error: \(error.text)")
  }

  /// The server puts an id on every answer. One without it is from something in
  /// between: the sign-in page of a Wi-Fi network also answers with 200.
  static func unreadable(_ response: HttpResponse, failure: String) -> AdtoError {
    guard let requestID = response.headers["x-request-id"] else {
      return .network("\(failure): the answer is not from AdTo")
    }
    return AdtoError(
      type: .unknown, message: "\(failure): the answer could not be read", statusCode: response.status,
      requestId: requestID)
  }

  /// From an answer with a status that means "no". The server says why in its
  /// body; a page of something in between says nothing, and then `failure` does.
  static func refused(_ response: HttpResponse, failure: String, nowMs: Int64) -> AdtoError {
    let error = Json(response.body)?.object?["error"]?.object
    var details = error?.values ?? [:]
    if let ms = RetryPolicy.retryAfterMs(response.headers["retry-after"], nowMs: nowMs) {
      details["retry_after_ms"] = .int(Int(ms))
    }
    return AdtoError(
      type: .api, message: error?["message"]?.string ?? "\(failure) (HTTP \(response.status))",
      statusCode: response.status, code: error?["code"]?.string,
      requestId: error?["request_id"]?.string ?? response.headers["x-request-id"], details: details)
  }
}
