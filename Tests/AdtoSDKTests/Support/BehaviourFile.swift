import Foundation

@testable import AdtoSDK

/// `Tests/BehaviourCases/behaviour-cases.json`: what every AdTo SDK must do. Its
/// README describes the format. Nothing here knows the SDK; `BehaviourRun` does.
struct BehaviourFile {
  struct Case {
    var id: String
    var platforms: [String]
    var start: JsonObject
    var steps: [JsonObject]
  }

  let json: JsonObject
  let cases: [Case]

  /// Checks the whole file first, so that a word this runner doesn't know is an
  /// error and never a step that nobody ran.
  init(_ json: Json) throws {
    try BehaviourFormat.file(json, "file")
    let object = json.object ?? [:]
    self.json = object
    cases = (object["cases"]?.array ?? []).compactMap(\.object).map { json in
      Case(
        id: json["id"]?.string ?? "", platforms: json["platforms"]?.array?.compactMap(\.string) ?? ["android", "ios"],
        start: json["start"]?.object ?? [:], steps: json["steps"]?.array?.compactMap(\.object) ?? [])
    }
    guard Set(cases.map(\.id)).count == cases.count else { throw BehaviourFormat.Problem("an id is used twice") }
  }

  static func read() throws -> BehaviourFile {
    guard let json = Json(try Repository.data("Tests/BehaviourCases/behaviour-cases.json")) else {
      throw BehaviourFormat.Problem("not JSON")
    }
    return try BehaviourFile(json)
  }

  /// What the case says, else what the file says.
  subscript(_ key: String) -> JsonObject { json[key]?.object ?? [:] }
}

/// The words of the format, and what can stand behind each.
enum BehaviourFormat {
  struct Problem: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
  }

  typealias Check = @Sendable (_ value: Json, _ place: String) throws -> Void

  /// "90s", "-7d", "1500ms".
  static func ms(_ text: String) throws -> Int64 {
    let units: [(String, Int64)] = [("ms", 1), ("s", 1_000), ("m", 60_000), ("h", 3_600_000), ("d", 86_400_000)]
    for (unit, ms) in units where text.hasSuffix(unit) {
      if let number = Int64(text.dropLast(unit.count)) { return number * ms }
    }
    throw Problem("\"\(text)\" is not a time such as 30s or -7d")
  }

  /// The name of the matcher that an object is, or nil for a plain object.
  static func matcher(_ object: JsonObject, _ place: String) throws -> String? {
    guard let name = object.pairs.map(\.key).first(where: { $0.hasPrefix("$") }) else { return nil }
    guard object.pairs.count == 1 else { throw Problem("\(place): a matcher stands alone") }
    return name
  }

  /// The one word of a step that says what it does.
  static func name(of step: JsonObject) throws -> String {
    guard let name = step.pairs.map(\.key).first(where: { $0 != "fails" }) else {
      throw Problem("a step without a name")
    }
    return name
  }

  // MARK: - Values

  private static func text(_ value: Json, _ place: String) throws {
    if value.string?.isEmpty ?? true { throw Problem("\(place): not a text") }
  }
  private static func bool(_ value: Json, _ place: String) throws {
    if value.bool == nil { throw Problem("\(place): not true or false") }
  }
  private static func int(_ value: Json, _ place: String) throws {
    guard case .int = value else { throw Problem("\(place): not a whole number") }
  }
  private static func any(_ value: Json, _ place: String) {}
  private static func offset(_ value: Json, _ place: String) throws {
    try text(value, place)
    _ = try ms(value.string ?? "")
  }
  private static func duration(_ value: Json, _ place: String) throws {
    try offset(value, place)
    if try ms(value.string ?? "") < 0 { throw Problem("\(place): time goes forward") }
  }

  private static func one(of names: [String]) -> Check {
    { value, place in
      if !names.contains(value.string ?? "") { throw Problem("\(place): \(value.text) is none of \(names)") }
    }
  }
  private static func list(_ item: @escaping Check) -> Check {
    { value, place in
      guard let values = value.array else { throw Problem("\(place): not a list") }
      for (index, value) in values.enumerated() { try item(value, "\(place)[\(index)]") }
    }
  }
  /// Any names.
  private static func map(_ item: @escaping Check) -> Check {
    { value, place in
      guard let object = value.object else { throw Problem("\(place): not an object") }
      for (key, value) in object.pairs { try item(value, "\(place).\(key)") }
    }
  }
  /// Only these names.
  private static func object(_ fields: [String: Check], needs: [String] = []) -> Check {
    { value, place in
      guard let object = value.object else { throw Problem("\(place): not an object") }
      for (key, value) in object.pairs {
        guard let check = fields[key] else { throw Problem("\(place): unknown name \"\(key)\"") }
        try check(value, "\(place).\(key)")
      }
      for name in needs where object[name] == nil { throw Problem("\(place): \"\(name)\" is missing") }
    }
  }

  /// A value with matchers anywhere in it.
  private static func expected(_ value: Json, _ place: String) throws {
    if value.array != nil { return try list(expected)(value, place) }
    guard let object = value.object else { return }
    guard let name = try matcher(object, place), let argument = object[name] else {
      return try map(expected)(value, place)
    }
    switch name {
    case "$absent", "$present":
      if argument != .bool(true) { throw Problem("\(place): \(name) takes true") }
    case "$save", "$same": try text(argument, place)
    case "$time", "$day": try offset(argument, place)
    case "$count": try int(argument, place)
    case "$not": break
    default: throw Problem("\(place): unknown matcher \(name)")
    }
  }

  /// A value in a file that a case writes: only times are computed.
  private static func written(_ value: Json, _ place: String) throws {
    if value.array != nil { return try list(written)(value, place) }
    guard let object = value.object else { return }
    guard let name = try matcher(object, place), let argument = object[name] else {
      return try map(written)(value, place)
    }
    guard name == "$time" || name == "$day" else { throw Problem("\(place): unknown value \(name)") }
    try offset(argument, place)
  }

  private static func contents(_ special: [String], _ inner: @escaping Check) -> Check {
    { value, place in
      if value.array != nil { return try list(inner)(value, place) }
      guard let object = value.object else { throw Problem("\(place): not an object or a list") }
      guard let name = try matcher(object, place), let argument = object[name] else {
        return try map(inner)(value, place)
      }
      guard special.contains(name) else { throw Problem("\(place): unknown contents \(name)") }
      if name == "$text" {
        if argument.string == nil { throw Problem("\(place): $text takes a text") }
      } else {
        try bool(argument, place)
      }
    }
  }

  // MARK: - The parts of the file

  private static let files = map(contents(["$text", "$unreadable", "$write_fails"], written))

  private static let answerFields = object([
    "status": int, "body": map(any), "wire": text, "headers": map(text), "delay": duration, "offline": bool,
    "checks_clock": bool,
  ])
  private static func answer(_ value: Json, _ place: String) throws {
    try (value.array == nil ? answerFields : list(answerFields))(value, place)
  }
  private static let answers = map(answer)

  private static let referrers = object(
    [
      "delay": duration,
      "stores": object(
        Dictionary(
          uniqueKeysWithValues: ["google_play", "huawei", "samsung", "xiaomi", "vivo"].map { store in
            (
              store,
              object(
                ["status": text, "referrer": text, "install_begin_ts": int, "installer": bool], needs: ["status"])
            )
          })),
    ], needs: ["stores"])

  private static let click = object([
    "url": text, "slug": text, "username": text, "in_app": bool, "resolved": bool,
  ])

  private static let requests = list(
    object(
      [
        "send": { value, place in
          let parts = (value.string ?? "").split(separator: " ", omittingEmptySubsequences: false)
          guard parts.count == 2, ["GET", "POST", "PUT", "DELETE"].contains(parts[0]), parts[1].hasPrefix("/") else {
            throw Problem("\(place): not \"METHOD /path\"")
          }
        },
        "body": expected, "headers": expected,
      ], needs: ["send"]))

  private static let expectations = object([
    "requests": requests, "all_requests": requests, "links": map(list(click)),
    "installs": map(list(object(["matched": bool, "install_id": text, "claim": text]))),
    "returned": map { value, place in if value != .null { try click(value, place) } },
    "enabled": bool, "files": map(contents(["$text", "$absent"], expected)), "referrer_reads": int,
  ])

  private static let calls: [String: Check] = [
    "launch": object([
      "config": object(["enabled": bool]), "link": text, "link_twice": bool, "from_recents": bool, "background": bool,
      "process": one(of: ["other"]),
    ]),
    "link": text,
    "handle_url": object(["url": text, "as": text], needs: ["url", "as"]),
    "set_enabled": bool,
    "identify": object(
      [
        "customer_id": text, "name": text, "email": text, "phone": text, "gender": one(of: ["female", "male"]),
        "sign_in_method": text,
      ], needs: ["customer_id"]),
    "logout": object([:]),
    "track_event": object(["name": text, "data": map(any), "times": int], needs: ["name"]),
    "track_conversion": object(
      [
        "revenue": { value, place in
          switch value {
          case .int, .double, .string("NaN"): break
          default: throw Problem("\(place): not a number or \"NaN\"")
          }
        },
        "currency": text, "event_name": text, "transaction_id": text, "store": one(of: ["app_store", "play"]),
        "transaction_type": one(of: ["purchase", "refund", "cancel"]),
      ], needs: ["revenue"]),
    "flush": object([:]),
  ]

  private static let otherSteps: [String: Check] = [
    "close": object([:]), "background": object([:]), "foreground": object([:]),
    "initial_link": object(["as": text], needs: ["as"]),
    "listen": object(["links": text, "installs": text]),
    "wait": duration,
    "answers": map { value, place in if value != .null { try answer(value, place) } },
    "referrers": referrers, "files": files,
    "together": list { value, place in try step(value, place, in: calls) },
    "expect": expectations,
  ]

  private static func step(_ value: Json, _ place: String, in steps: [String: Check]) throws {
    guard let object = value.object else { throw Problem("\(place): not an object") }
    let name = try name(of: object)
    guard let check = steps[name], let argument = object[name] else {
      throw Problem("\(place): unknown step \"\(name)\"")
    }
    for (other, value) in object.pairs where other != name {
      guard other == "fails", name == "launch" || name == "set_enabled" else {
        throw Problem("\(place): unknown name \"\(other)\" beside \"\(name)\"")
      }
      try bool(value, place)
    }
    try check(argument, "\(place).\(name)")
  }

  static func file(_ json: Json, _ place: String) throws {
    guard json.object?["format"] == .int(1) else { throw Problem("this runner reads format 1") }
    let setups = json.object?["setups"]?.object?.pairs.map(\.key) ?? []
    let steps = calls.merging(otherSteps) { one, _ in one }
    try object(
      [
        "format": int, "about": text,
        "config": object(
          ["api_key": text, "base_url": text, "link_root_domain": text],
          needs: ["api_key", "base_url", "link_root_domain"]),
        "setups": map(files), "answers": answers, "referrers": referrers,
        "cases": list { value, place in
          try object(
            [
              "id": text, "topic": text, "about": text, "source": list(text),
              "platforms": list(one(of: ["android", "ios"])), "native_only": text,
              "start": object([
                "setup": one(of: setups), "files": files, "answers": answers, "referrers": referrers,
                "server_ahead": offset,
                "info_plist": object(["NSAdvertisingAttributionReportEndpoint": text, "AttributionCopyEndpoint": text]),
              ]),
              "steps": list { try step($0, $1, in: steps) },
            ], needs: ["id", "topic", "about", "source", "steps"])(value, value.object?["id"]?.string ?? place)
        },
      ], needs: ["format", "config", "setups", "answers", "referrers", "cases"])(json, place)
  }
}
