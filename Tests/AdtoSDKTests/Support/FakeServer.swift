import Foundation

@testable import AdtoSDK

/// The server and the network. It stays when the app is closed.
final class FakeServer: Sendable {
  struct Request: Sendable {
    var method: String
    /// Without the query.
    var path: String
    var query: [String: String]
    /// Names in lower case.
    var headers: [String: String]
    var body: Json?
    /// The same as it was sent.
    var bytes: Data?
    /// On the phone's clock.
    var sentAtMs: Int64

    /// Such as "POST /api/v1/events".
    var line: String { "\(method) \(path)" }
    /// The time it was signed for, in seconds.
    var signedAt: Int64? { headers["x-adto-timestamp"].flatMap { Int64($0) } }
  }

  struct Reply: Sendable {
    var status = 200
    var body = #"{"ok":true}"#
    var headers: [String: String] = [:]
    var delayMs: Int64 = 0
    var failure: TransportException?

    static func json(_ body: String, status: Int = 200, delayMs: Int64 = 0) -> Reply {
      Reply(status: status, body: body, delayMs: delayMs)
    }

    /// One of the server's own sample answers.
    static func wire(_ name: String, delayMs: Int64 = 0) -> Reply {
      Reply(body: (try? Repository.text("Tests/Fixtures/wire/\(name).json")) ?? "", delayMs: delayMs)
    }

    static func error(_ status: Int, _ code: String) -> Reply {
      Reply(status: status, body: #"{"error":{"code":"\#(code)","message":"refused","request_id":"r"}}"#)
    }

    static func fails(_ kind: TransportFailure, _ text: String = "offline") -> Reply {
      Reply(failure: TransportException(kind: kind, text: text))
    }
  }

  private struct State {
    var requests: [Request] = []
    var notSent: [String] = []
    var replies: [String: [Reply]] = [:]
    var answer: (@Sendable (Request) -> Reply?)?
    var answerHolds: [String: Hold] = [:]
    var startHolds: [String: Hold] = [:]
    var connectionHolds: [String: Hold] = [:]
    var aheadMs: Int64 = 0
    var tellsTime = true
  }

  let time: FakeTime
  private let state = Locked(State())

  init(time: FakeTime) {
    self.time = time
  }

  /// Every request that left the phone, in order.
  var requests: [Request] { state.withLock { $0.requests } }
  var lines: [String] { requests.map(\.line) }
  func requests(to path: String) -> [Request] { requests.filter { $0.path == path } }
  /// Requests that did not leave because their permit was revoked.
  var notSent: [String] { state.withLock { $0.notSent } }
  func forgetRequests() { state.withLock { $0.requests = [] } }

  /// The answers for a path, one for each request; the last one is repeated. A
  /// `*` in the path stands for one part of it.
  func reply(to path: String, _ replies: Reply...) {
    state.withLock { $0.replies[path] = replies }
  }

  /// Decides before `reply(to:)`. Nil: leave it to that.
  func answer(_ answer: (@Sendable (Request) -> Reply?)?) {
    state.withLock { $0.answer = answer }
  }

  /// Requests to the path leave, and are answered only after `release`.
  func holdAnswers(to path: String) -> Hold {
    let hold = Hold()
    state.withLock { $0.answerHolds[path] = hold }
    return hold
  }

  /// Requests to the path stop directly before they ask whether they may start.
  func holdStart(of path: String) -> Hold {
    let hold = Hold()
    state.withLock { $0.startHolds[path] = hold }
    return hold
  }

  /// Requests to the path have started, and nothing of them leaves the phone
  /// until `release`.
  func holdConnection(to path: String) -> Hold {
    let hold = Hold()
    state.withLock { $0.connectionHolds[path] = hold }
    return hold
  }

  /// How far the server's clock is ahead of the phone's. A phone that is an
  /// hour behind has a server that is an hour ahead.
  var aheadMs: Int64 {
    get { state.withLock { $0.aheadMs } }
    set { state.withLock { $0.aheadMs = newValue } }
  }

  var nowMs: Int64 { time.wallMs() + aheadMs }

  /// Whether answers carry `Date` and `x-request-id`, as the real ones do.
  var tellsTime: Bool {
    get { state.withLock { $0.tellsTime } }
    set { state.withLock { $0.tellsTime = newValue } }
  }

  // MARK: - For the transport

  fileprivate func startHold(_ path: String) -> Hold? { state.withLock { $0.startHolds[path] } }
  fileprivate func connectionHold(_ path: String) -> Hold? { state.withLock { $0.connectionHolds[path] } }
  fileprivate func answerHold(_ path: String) -> Hold? { state.withLock { $0.answerHolds[path] } }
  fileprivate func refused(_ request: Request) { state.withLock { $0.notSent.append(request.line) } }

  /// The answer is chosen when the request arrives.
  fileprivate func receive(_ request: Request) -> Reply {
    let answer = state.withLock { state in
      state.requests.append(request)
      return state.answer
    }
    if let reply = answer?(request) { return reply }
    let canned: Reply? = state.withLock { state in
      guard let pattern = Self.pattern(for: request.path, in: state.replies.keys) else { return nil }
      let left = state.replies[pattern] ?? []
      if left.count > 1 { state.replies[pattern]?.removeFirst() }
      return left.first
    }
    if let canned { return canned }
    if request.path == "/api/v1/app-installs" { return .wire("install-verdict-organic") }
    if request.path.hasSuffix("/claim") { return Claims.unchanged }
    if request.path == "/api/v1/sdk-config" { return .wire("sdk-config") }
    if request.path.hasPrefix("/api/v1/resolve/") { return .wire("resolution") }
    return Reply()
  }

  private static func pattern(for path: String, in patterns: some Collection<String>) -> String? {
    if patterns.contains(path) { return path }
    let parts = path.split(separator: "/")
    return patterns.first { pattern in
      let wanted = pattern.split(separator: "/")
      return wanted.count == parts.count && zip(wanted, parts).allSatisfy { $0 == "*" || $0 == $1 }
    }
  }

  fileprivate func response(_ reply: Reply) -> HttpResponse {
    var headers = ["content-type": "application/json"]
    if tellsTime {
      headers["date"] = HttpDateText.text(ms: nowMs)
      headers["x-request-id"] = "r-\(requests.count)"
    }
    headers.merge(reply.headers) { _, own in own }
    return HttpResponse(status: reply.status, headers: headers, body: Data(reply.body.utf8))
  }
}

/// What a request of the running app goes through.
struct FakeTransport: HttpTransport {
  let server: FakeServer
  let process: FakeProcess

  func send(_ request: HttpRequest, permit: SendPermit?) async throws(TransportException) -> HttpResponse? {
    let parts = UrlParts(request.url)
    let seen = FakeServer.Request(
      method: request.method,
      path: "/" + (parts?.pathSegments ?? []).joined(separator: "/"),
      query: Dictionary(parts?.queryPairs.map { ($0.key, $0.value) } ?? []) { _, last in last },
      headers: Dictionary(request.headers.map { ($0.name.lowercased(), $0.value) }) { _, last in last },
      body: request.body.flatMap { Json($0) }, bytes: request.body,
      sentAtMs: server.time.wallMs())

    await server.startHold(seen.path)?.wait()
    try checkAlive()
    // As in the real one: a no stops it until its body leaves, or until the
    // answer when it has none.
    let withdrawn = Withdrawal()
    guard permit?.begin(withdraw: { withdrawn.withdraw() }) ?? true else {
      server.refused(seen)
      return nil
    }
    let endMs = server.time.monoMs() + request.timeoutMs
    if let hold = server.connectionHold(seen.path) {
      try await wait(until: endMs, withdrawn) { hold.add($0) }
    }
    guard request.body == nil ? !withdrawn.isWithdrawn : withdrawn.close() else {
      server.refused(seen)
      return nil
    }
    let reply = server.receive(seen)
    if let hold = server.answerHold(seen.path) { try await wait(until: endMs, withdrawn) { hold.add($0) } }
    if reply.delayMs > 0 {
      try await wait(until: endMs, withdrawn) { answer in
        _ = server.time.after(reply.delayMs) { answer.give(()) }
      }
    }
    guard request.body != nil || withdrawn.close() else { return nil }
    if let failure = reply.failure { throw failure }
    return server.response(reply)
  }

  /// Waits for the network, but not longer than the request may take.
  private func wait(
    until endMs: Int64, _ withdrawn: Withdrawal, _ start: (Answer<Void>) -> Void
  ) async throws(TransportException) {
    let isTooLate = Locked(false)
    var timer: (any Cancellable)?
    let answer: Void? = await firstAnswer { answer in
      timer = server.time.after(endMs - server.time.monoMs()) {
        isTooLate.withLock { $0 = true }
        answer.give(nil)
      }
      withdrawn.end(answer)
      start(answer)
    }
    timer?.cancel()
    try checkAlive()
    if withdrawn.isWithdrawn { return }
    if isTooLate.withLock({ $0 }) { throw TransportException(kind: .timeout, text: "timed out") }
    if answer == nil { throw TransportException(kind: .connection, text: "cancelled") }
  }

  private func checkAlive() throws(TransportException) {
    if !process.isAlive { throw TransportException(kind: .connection, text: "the app was closed") }
  }
}

/// Whether a no still stops a request, and what waits for the network then.
private final class Withdrawal: Sendable {
  private let state = Locked((isOpen: true, isWithdrawn: false, waiting: Answer<Void>()))

  var isWithdrawn: Bool { state.withLock { $0.isWithdrawn } }

  func withdraw() {
    let waiting: Answer<Void>? = state.withLock { state in
      guard state.isOpen else { return nil }
      state.isWithdrawn = true
      return state.waiting
    }
    waiting?.give(nil)
  }

  /// From here on a no comes too late. False when it came before.
  func close() -> Bool {
    state.withLock { state in
      state.isOpen = false
      return !state.isWithdrawn
    }
  }

  /// `answer` ends when the request is stopped.
  func end(_ answer: Answer<Void>) {
    let isWithdrawn = state.withLock { state in
      state.waiting = answer
      return state.isWithdrawn
    }
    if isWithdrawn { answer.give(nil) }
  }
}

/// `Date` headers, such as "Fri, 25 Dec 2026 12:00:00 GMT".
enum HttpDateText {
  static func text(ms: Int64) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(identifier: "GMT")
    format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    return format.string(from: IsoTime.date(ms: ms))
  }
}
