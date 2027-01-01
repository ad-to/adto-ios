import Foundation

@testable import AdtoSDK

/// Runs one case of `behaviour-cases.json` against the whole SDK.
final class BehaviourRun {
  /// What a case expected and did not get.
  struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  private struct Call {
    var name: String
    var mustFail: Bool
    var answer: Answer<String?>
  }

  /// A list that something is added to and a case checks bit by bit.
  private final class Log: Sendable {
    private let state = Locked((all: [Json](), checked: 0))
    func add(_ value: Json) { state.withLock { $0.all.append(value) } }
    var unchecked: [Json] { state.withLock { Array($0.all[$0.checked...]) } }
    func take() -> [Json] {
      defer { state.withLock { $0.checked = $0.all.count } }
      return unchecked
    }
  }

  private let file: BehaviourFile
  private let behaviourCase: BehaviourFile.Case
  private let h: Harness
  private var isRunning = false
  private var isWaitingForAScreen = false
  private var requests: [FakeServer.Request] = []
  private var calls: [Call] = []
  private var listeners: [String: Log] = [:]
  private var returned: [String: Answer<Json>] = [:]
  private var saved: [String: Json] = [:]

  init(_ file: BehaviourFile, _ behaviourCase: BehaviourFile.Case, wiring: Wiring) {
    self.file = file
    self.behaviourCase = behaviourCase
    h = Harness(wiring: wiring)
  }

  func run() async throws {
    let start = behaviourCase.start
    let answers = BehaviourAnswers(file, server: h.server)
    if let setup = start["setup"]?.string { try write(file["setups"][setup]?.object ?? [:]) }
    try write(start["files"]?.object ?? [:])
    answers.replace(start["answers"]?.object ?? [:])
    if let ahead = start["server_ahead"]?.string { h.server.aheadMs = try BehaviourFormat.ms(ahead) }
    h.device.values.infoTexts = Dictionary(
      uniqueKeysWithValues: (start["info_plist"]?.object?.pairs ?? []).map { ($0.key, $0.value.string ?? "") })
    for (index, step) in behaviourCase.steps.enumerated() {
      let name = try BehaviourFormat.name(of: step)
      do {
        try await self.step(name, step, answers)
        try await checkCalls()
      } catch let failure as Failure {
        throw Failure(description: "step \(index + 1) (\(name)): \(failure)")
      }
    }
    try checkDeliveries()
    takeRequests()
    let left = requests.filter { !Self.isBackground($0.line) }
    if !left.isEmpty { throw Failure(description: "sent and not expected: \(left.map(\.line))") }
    await h.close()
  }

  // MARK: - Steps

  private func step(_ name: String, _ step: JsonObject, _ answers: BehaviourAnswers) async throws {
    let value = step[name] ?? .null
    switch name {
    case "close":
      guard isRunning else { throw BehaviourFormat.Problem("close: the app is not running") }
      try checkDeliveries()
      takeRequests()
      await h.relaunch()
      (isRunning, calls, listeners) = (false, [], [:])
    case "background": break
    case "foreground": showScreen()
    case "listen":
      for (what, name) in value.object?.pairs ?? [] { listen(what, name.string ?? "") }
    case "initial_link":
      let answer = keep(value)
      _ = h.call { adto in answer.give(Self.json(await adto.getInitialLink())) }
    case "wait": await h.advance(try BehaviourFormat.ms(value.string ?? ""))
    case "answers": answers.replace(value.object ?? [:])
    case "referrers": break
    case "files": try write(value.object ?? [:])
    case "together":
      h.jobs.pause()
      for part in value.array?.compactMap(\.object) ?? [] { try call(BehaviourFormat.name(of: part), part) }
      showFirstScreen()
      h.jobs.resume()
    case "expect": return try await expect(value.object ?? [:])
    default:
      try call(name, step)
      showFirstScreen()
    }
    await h.settle()
  }

  /// Posts what the call of the app posts, in the order of the case. The calls
  /// that wait for an answer are made without waiting.
  private func call(_ name: String, _ step: JsonObject) throws {
    let value = step[name] ?? .null
    let fields = value.object ?? [:]
    func text(_ key: String) -> String? { fields[key]?.string }
    /// The value whose name on the wire this is.
    func named<Value>(_ key: String, _ values: [Value], _ wire: (Value) -> String) throws -> Value? {
      guard let text = text(key) else { return nil }
      guard let value = values.first(where: { wire($0) == text }) else {
        throw BehaviourFormat.Problem("\(name): unknown value \"\(text)\"")
      }
      return value
    }
    switch name {
    case "launch":
      guard !isRunning else { throw BehaviourFormat.Problem("launch: the app is already running") }
      isRunning = true
      var config = AdtoConfig(apiKey: file["config"]["api_key"]?.string ?? "")
      config.baseUrl = file["config"]["base_url"]?.string ?? ""
      config.linkRootDomain = file["config"]["link_root_domain"]?.string ?? ""
      config.enabled = fields["config"]?.object?["enabled"]?.bool ?? true
      h.adto.initialize(config)
      isWaitingForAScreen = fields["background"]?.bool != true
      if isWaitingForAScreen {
        let link = text("link")
        h.line.post { $0.core.sceneConnected(link) }
        if let link, fields["link_twice"]?.bool == true { h.adto.receive(try Self.url(link)) }
      }
    case "link": h.adto.receive(try Self.url(value.string))
    case "handle_url":
      let answer = keep(value)
      let url = try Self.url(text("url")).absoluteString
      let click = Answer<AdtoLinkClick>()
      h.line.post { $0.core.handleUrl(url, click) }
      h.jobs.start { answer.give(Self.json(await click.value())) }
    case "set_enabled":
      let answer = Answer<String?>()
      let isOn = value.bool == true
      h.line.post { line in
        if case .failure(let error) = line.core.setEnabled(isOn) {
          answer.give(.some(error.message))
        } else {
          answer.give(.some(nil))
        }
      }
      calls.append(Call(name: name, mustFail: step["fails"]?.bool == true, answer: answer))
    case "identify":
      h.adto.identify(
        customerId: text("customer_id") ?? "", name: text("name"), email: text("email"), phone: text("phone"),
        gender: text("gender").map { $0 == "female" ? .female : .male },
        // This SDK has no word for a method that the app doesn't know: it is left out.
        signInMethod: text("sign_in_method") == "unknown"
          ? nil
          : try named(
            "sign_in_method", [.email, .google, .apple, .facebook, .github, .phone, .guest, .other], \.wire))
    case "logout": h.line.post { $0.core.logout(Answer()) }
    case "flush": h.line.post { $0.core.flush(Answer()) }
    case "track_event":
      let data = fields["data"]?.object?.pairs.map { ($0.key, Self.value($0.value)) } ?? []
      for _ in 0..<(fields["times"]?.int ?? 1) {
        h.adto.trackEvent(text("name") ?? "", data: Dictionary(uniqueKeysWithValues: data))
      }
    case "track_conversion":
      h.adto.trackConversion(
        revenue: Self.number(fields["revenue"]), currency: text("currency"), eventName: text("event_name"),
        transactionId: text("transaction_id"), store: try named("store", [.appStore, .play], \.wire),
        transactionType: try named("transaction_type", [.purchase, .refund, .cancel], \.wire) ?? .purchase)
    default: throw BehaviourFormat.Problem("unknown step \"\(name)\"")
    }
  }

  private func showFirstScreen() {
    if isWaitingForAScreen { showScreen() }
  }

  /// iOS tells both each time the app comes to the screen, also the first time.
  private func showScreen() {
    isWaitingForAScreen = false
    h.starts.sceneActive()
    h.starts.becameActive()
  }

  private func listen(_ what: String, _ name: String) {
    let log = Log()
    listeners[name] = log
    if what == "links" {
      let clicks = h.adto.linkClicks
      h.jobs.start { for await click in clicks { log.add(Self.json(click)) } }
    } else {
      let installs = h.adto.installs
      h.jobs.start {
        for await install in installs {
          log.add(
            .object([
              "matched": .bool(install.matched), "install_id": Json(install.installId), "claim": Json(install.claim),
            ]))
        }
      }
    }
  }

  private func keep(_ value: Json) -> Answer<Json> {
    let answer = Answer<Json>()
    returned[value.object?["as"]?.string ?? ""] = answer
    return answer
  }

  // MARK: - Files

  private static func file(_ name: String) throws -> StateFile {
    guard let file = StateFile(rawValue: name) else { throw BehaviourFormat.Problem("no file \"\(name)\"") }
    return file
  }

  private func write(_ files: JsonObject) throws {
    for (name, contents) in files.pairs {
      let file = try Self.file(name)
      let object = contents.object ?? [:]
      if let lines = contents.array {
        h.disk[file] = try lines.map { try startValue($0).text + "\n" }.joined()
      } else if let text = object["$text"]?.string {
        h.disk[file] = text
      } else if let isUnreadable = object["$unreadable"]?.bool {
        h.disk.failReads(of: file, isUnreadable)
        continue
      } else if let fails = object["$write_fails"]?.bool {
        // Other SDKs empty a file by writing it. This one deletes it.
        h.disk.failWrites(of: file, fails)
        h.disk.failDeletes(of: file, fails)
        continue
      } else {
        var contents = try startValue(contents).object ?? [:]
        // The other SDKs don't write whose settings these are. Without that this
        // one takes none.
        if file == .serverSettings, contents["owner"] == nil {
          var config = AdtoConfig(apiKey: self.file["config"]["api_key"]?.string ?? "")
          config.baseUrl = self.file["config"]["base_url"]?.string ?? ""
          contents["owner"] = .string(SdkSettingsStore.owner(of: config))
        }
        h.disk[file] = Json.object(contents).text
      }
      h.disk.failReads(of: file, false)
    }
  }

  private func startValue(_ value: Json) throws -> Json {
    if let values = value.array { return .array(try values.map(startValue)) }
    guard let object = value.object else { return value }
    if let offset = object["$time"]?.string {
      return .string(IsoTime.text(ms: h.time.wallMs() + (try BehaviourFormat.ms(offset))))
    }
    if let offset = object["$day"]?.string { return .string(try day(offset)) }
    var result = JsonObject()
    for (key, value) in object.pairs { result[key] = try startValue(value) }
    return .object(result)
  }

  private func day(_ offset: String) throws -> String {
    IsoTime.day(ms: h.time.wallMs() + (try BehaviourFormat.ms(offset)))
  }

  // MARK: - Checks

  private static func isBackground(_ line: String) -> Bool {
    line == "GET /api/v1/sdk-config" || line == "POST /api/v1/device-ping" || line.hasPrefix("GET /api/v1/resolve/")
  }

  private func takeRequests() {
    requests += h.server.requests
    h.server.forgetRequests()
  }

  private func expect(_ expected: JsonObject) async throws {
    for (what, value) in expected.pairs {
      switch what {
      case "requests", "all_requests":
        try expectRequests(value.array?.compactMap(\.object) ?? [], all: what == "all_requests")
      case "links", "installs":
        for (name, entries) in value.object?.pairs ?? [] {
          guard let log = listeners[name] else { throw BehaviourFormat.Problem("nobody listens as \"\(name)\"") }
          try same(entries, .array(log.take()), "\(what).\(name)")
        }
      case "returned":
        for (name, click) in value.object?.pairs ?? [] {
          guard let answer = returned[name], answer.isGiven else {
            throw Failure(description: "returned.\(name): the call has not returned")
          }
          try same(click, await answer.value() ?? .null, "returned.\(name)")
        }
      case "enabled": try same(value, .bool(await h.core { $0.isEnabled }), what)
      case "files": for (name, contents) in value.object?.pairs ?? [] { try expectFile(name, contents) }
      case "referrer_reads": break
      default: throw BehaviourFormat.Problem("unknown expectation \"\(what)\"")
      }
    }
  }

  private func expectRequests(_ expected: [JsonObject], all: Bool) throws {
    takeRequests()
    let listed = expected.compactMap { $0["send"]?.string }
    let sent = requests.filter { all || !Self.isBackground($0.line) || listed.contains($0.line) }
    requests = []
    for line in Set(listed + sent.map(\.line)).sorted() {
      let want = expected.filter { $0["send"]?.string == line }
      let got = sent.filter { $0.line == line }
      guard want.count == got.count else {
        throw Failure(
          description: "\(line): \(got.count) sent, expected \(want.count) \(got.map { $0.body?.text ?? "" })")
      }
      for (index, request) in got.enumerated() {
        let place = got.count == 1 ? line : "\(line) no. \(index + 1)"
        if let body = want[index]["body"] {
          try same(body, request.body ?? .null, "\(place) body", nowMs: request.sentAtMs)
        }
        if let headers = want[index]["headers"] {
          var sent = JsonObject()
          for (name, value) in request.headers { sent[name] = .string(value) }
          try same(headers, .object(sent), "\(place) headers", nowMs: request.sentAtMs)
        }
      }
    }
  }

  private func expectFile(_ name: String, _ expected: Json) throws {
    let text = h.disk[try Self.file(name)]
    if expected.object?["$absent"] != nil {
      if let text { throw Failure(description: "\(name) is there: \(text)") }
    } else if let wanted = expected.object?["$text"] {
      try same(wanted, Json(text) ?? .null, name)
    } else if expected.array != nil {
      let lines = (text ?? "").split(separator: "\n").map { Json(String($0)) ?? .string("not JSON: \($0)") }
      try same(expected, .array(lines), name)
    } else {
      guard let text else { throw Failure(description: "\(name) is not there") }
      guard let contents = Json(text) else { throw Failure(description: "\(name) is not JSON: \(text)") }
      try same(expected, contents, name)
    }
  }

  /// A call that failed though the case does not say so, or did not though it does.
  private func checkCalls() async throws {
    for call in calls where call.answer.isGiven {
      let error = await call.answer.value() ?? nil
      if !call.mustFail, let error { throw Failure(description: "\(call.name) failed: \(error)") }
      if call.mustFail, error == nil { throw Failure(description: "\(call.name) did not fail") }
    }
    calls.removeAll { $0.answer.isGiven }
  }

  private func checkDeliveries() throws {
    for (name, log) in listeners where !log.unchecked.isEmpty {
      throw Failure(description: "delivered to \"\(name)\" and not expected: \(log.unchecked.map(\.text))")
    }
  }

  // MARK: - Comparing

  /// - Parameter nowMs: the moment from which `$time` counts.
  private func same(_ expected: Json, _ actual: Json, _ place: String, nowMs: Int64? = nil) throws {
    func fail(_ text: String) -> Failure { Failure(description: "\(place) \(text)") }
    let nowMs = nowMs ?? h.time.wallMs()
    if let values = expected.array {
      guard let got = actual.array, got.count == values.count else {
        throw fail("is \(actual.text), expected \(values.count) entries")
      }
      for (index, (value, got)) in zip(values, got).enumerated() {
        try same(value, got, "\(place)[\(index)]", nowMs: nowMs)
      }
      return
    }
    guard let object = expected.object else {
      if !Self.isEqual(expected, actual) { throw fail("is \(actual.text), expected \(expected.text)") }
      return
    }
    guard let matcher = try BehaviourFormat.matcher(object, place), let argument = object[matcher] else {
      guard let got = actual.object else { throw fail("is \(actual.text), no object") }
      for (key, value) in object.pairs {
        if value.object?["$absent"] != nil {
          if let got = got[key] { throw fail("\(key) is \(got.text), expected none") }
          continue
        }
        guard let got = got[key] else { throw fail("\(key) is missing in \(actual.text)") }
        try same(value, got, "\(place).\(key)", nowMs: nowMs)
      }
      return
    }
    switch matcher {
    case "$present": if actual == .null { throw fail("is null") }
    case "$save":
      if actual == .null { throw fail("is null") }
      saved[argument.string ?? ""] = actual
    case "$same":
      guard let value = saved[argument.string ?? ""] else {
        throw BehaviourFormat.Problem("\(place): nothing was saved as \(argument.text)")
      }
      if value != actual { throw fail("is \(actual.text), expected the same as before: \(value.text)") }
    case "$not": if Self.isEqual(argument, actual) { throw fail("is \(actual.text)") }
    case "$count":
      if actual.array.map({ Int64($0.count) }) != argument.int { throw fail("is \(actual.text), not \(argument.text)") }
    case "$day":
      if actual.string != (try day(argument.string ?? "")) { throw fail("is \(actual.text), not \(argument.text)") }
    case "$time":
      let text = actual.string ?? ""
      let time = Int64(text).map { $0 * 1_000 } ?? IsoTime.ms(text)
      let wanted = nowMs + (try BehaviourFormat.ms(argument.string ?? ""))
      guard let time, abs(time - wanted) <= 2_000 else {
        throw fail("is \(actual.text), not \(argument.text) from then")
      }
    default: throw BehaviourFormat.Problem("\(place): unknown matcher \(matcher)")
    }
  }

  /// 5 and 5.0 are the same number.
  private static func isEqual(_ one: Json, _ other: Json) -> Bool {
    let (left, right) = (number(one), number(other))
    return one == other || (!left.isNaN && left == right)
  }

  private static func number(_ value: Json?) -> Double {
    switch value {
    case .int(let value): Double(value)
    case .double(let value): value
    default: .nan
    }
  }

  // MARK: - Values

  private static func url(_ text: String?) throws -> URL {
    guard let text, let url = URL(string: text) else { throw BehaviourFormat.Problem("no address: \(text ?? "")") }
    return url
  }

  private static func json(_ click: AdtoLinkClick?) -> Json {
    guard let click else { return .null }
    return .object([
      "url": .string(click.originalUrl), "slug": .string(click.slug), "username": .string(click.username),
      "in_app": .bool(click.inApp), "resolved": .bool(click.linkResolution != nil),
    ])
  }

  private static func value(_ json: Json) -> AdtoValue {
    switch json {
    case .null: .null
    case .bool(let value): .bool(value)
    case .int(let value): .int(Int(value))
    case .double(let value): .double(value)
    case .string(let value): .string(value)
    case .array(let values): .array(values.map(value))
    case .object(let object): .object(Dictionary(object.pairs.map { ($0.key, value($0.value)) }) { _, last in last })
    }
  }
}

/// What the server answers: what the case says, else what the file says. In each
/// the exact path, then a pattern, then `*`.
private final class BehaviourAnswers: Sendable {
  private let own = Locked((answers: JsonObject(), given: [String: Int]()))
  private let standard: JsonObject

  init(_ file: BehaviourFile, server: FakeServer) {
    standard = file["answers"]
    server.answer { [self, unowned server] request in reply(request, server) }
  }

  func replace(_ changes: JsonObject) {
    own.withLock { own in
      for (path, answer) in changes.pairs {
        own.given[path] = nil
        own.answers[path] = answer == .null ? nil : answer
      }
    }
  }

  private static func key(for path: String, in answers: JsonObject) -> String? {
    let parts = path.split(separator: "/")
    let keys = answers.pairs.map(\.key)
    return keys.first { $0 == path }
      ?? keys.first { key in
        let wanted = key.split(separator: "/")
        return key != "*" && wanted.count == parts.count && zip(wanted, parts).allSatisfy { $0 == "*" || $0 == $1 }
      } ?? keys.first { $0 == "*" }
  }

  private func reply(_ request: FakeServer.Request, _ server: FakeServer) -> FakeServer.Reply {
    let standard = Self.key(for: request.path, in: standard).flatMap { self.standard[$0]?.object } ?? [:]
    let answer: JsonObject = own.withLock { own in
      guard let key = Self.key(for: request.path, in: own.answers) else { return standard }
      guard let list = own.answers[key]?.array else { return own.answers[key]?.object ?? [:] }
      let number = own.given[key, default: 0]
      own.given[key] = number + 1
      return list[min(number, list.count - 1)].object ?? [:]
    }
    let delayMs = answer["delay"]?.string.flatMap { try? BehaviourFormat.ms($0) } ?? 0
    if answer["offline"]?.bool == true {
      var reply = FakeServer.Reply.fails(.connection)
      reply.delayMs = delayMs
      return reply
    }
    if answer["checks_clock"]?.bool == true, let signedAt = request.signedAt,
      abs(server.nowMs / 1_000 - signedAt) > 30 * 60
    {
      var refusal = FakeServer.Reply.error(401, "stale_timestamp")
      refusal.delayMs = delayMs
      return refusal
    }
    let named = answer["body"] == nil && answer["wire"] == nil ? standard : answer
    var reply = named["wire"]?.string.map { FakeServer.Reply.wire($0) } ?? .json(named["body"]?.text ?? "{}")
    reply.status = Int(answer["status"]?.int ?? 200)
    reply.delayMs = delayMs
    for (name, value) in answer["headers"]?.object?.pairs ?? [] { reply.headers[name] = value.string }
    return reply
  }
}
