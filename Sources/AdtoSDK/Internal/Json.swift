import Foundation

/// A JSON value. Objects keep the order of their keys, and `text` writes every
/// value as the other AdTo SDKs do: a text that one SDK saved must equal the
/// text that another one makes of the same values.
enum Json: Sendable, Equatable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([Json])
  case object(JsonObject)
}

/// The keys and values of a JSON object, in order.
struct JsonObject: Sendable, Equatable {
  private(set) var pairs: [(key: String, value: Json)] = []

  static func == (one: JsonObject, other: JsonObject) -> Bool {
    one.pairs.elementsEqual(other.pairs) { $0.key == $1.key && $0.value == $1.value }
  }

  /// Nil when the key is not there. Setting nil removes it, `.null` does not.
  subscript(_ key: String) -> Json? {
    get { pairs.first { $0.key == key }?.value }
    set {
      let place = pairs.firstIndex { $0.key == key }
      switch (place, newValue) {
      case (let place?, let value?): pairs[place].value = value
      case (let place?, nil): pairs.remove(at: place)
      case (nil, let value?): pairs.append((key, value))
      case (nil, nil): break
      }
    }
  }
}

/// For the body of a request: a key whose value is nil is left out.
extension JsonObject: ExpressibleByDictionaryLiteral {
  init(dictionaryLiteral elements: (String, Json?)...) {
    for (key, value) in elements {
      if let value { self[key] = value }
    }
  }
}

extension Json {
  // Nil stays nil, so an optional value can be left out of an object.
  init?(_ value: String?) {
    guard let value else { return nil }
    self = .string(value)
  }

  init?(_ value: Int64?) {
    guard let value else { return nil }
    self = .int(value)
  }

  init?(_ value: Bool?) {
    guard let value else { return nil }
    self = .bool(value)
  }

  // A value of another type is nil, never a crash.
  var string: String? { if case .string(let value) = self { value } else { nil } }
  var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
  var array: [Json]? { if case .array(let value) = self { value } else { nil } }
  var object: JsonObject? { if case .object(let value) = self { value } else { nil } }

  /// Also of a number with a fraction, which is cut off.
  var int: Int64? {
    switch self {
    case .int(let value): value
    case .double(let value): Int64(exactly: value.rounded(.towardZero))
    default: nil
    }
  }
}

// MARK: - Writing

extension Json {
  var text: String {
    var text = ""
    write(to: &text)
    return text
  }

  var data: Data { Data(text.utf8) }

  private func write(to text: inout String) {
    switch self {
    case .null: text += "null"
    case .bool(let value): text += value ? "true" : "false"
    case .int(let value): text += String(value)
    // JSON has no such numbers. Whoever makes the value drops them; this only
    // keeps the text readable.
    case .double(let value): text += value.isFinite ? "\(value)" : "null"
    case .string(let value): Self.write(value, to: &text)
    case .array(let values):
      text += "["
      for (index, value) in values.enumerated() {
        if index > 0 { text += "," }
        value.write(to: &text)
      }
      text += "]"
    case .object(let object):
      text += "{"
      for (index, pair) in object.pairs.enumerated() {
        if index > 0 { text += "," }
        Self.write(pair.key, to: &text)
        text += ":"
        pair.value.write(to: &text)
      }
      text += "}"
    }
  }

  /// `/` and letters outside ASCII stay as they are.
  private static func write(_ value: String, to text: inout String) {
    text += "\""
    for scalar in value.unicodeScalars {
      switch scalar {
      case "\"": text += "\\\""
      case "\\": text += "\\\\"
      case "\u{8}": text += "\\b"
      case "\t": text += "\\t"
      case "\n": text += "\\n"
      case "\u{C}": text += "\\f"
      case "\r": text += "\\r"
      case _ where scalar.value < 0x20:
        text += scalar.value < 0x10 ? "\\u000" : "\\u00"
        text += String(scalar.value, radix: 16)
      default: text.unicodeScalars.append(scalar)
      }
    }
    text += "\""
  }
}

// MARK: - Reading

extension Json {
  /// Nil when it is not JSON. A byte-order mark at the start and bytes that are
  /// not UTF-8 don't make it unreadable. The keys of an object come in the order
  /// of the alphabet, because the system's parser does not keep theirs.
  init?(_ data: Data) {
    var text = String(decoding: data, as: UTF8.self)[...]
    while text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
    let clean = Data(text.utf8)
    guard let value = try? JSONSerialization.jsonObject(with: clean, options: .fragmentsAllowed) else { return nil }
    self.init(loose: value)
  }

  init?(_ text: String) {
    self.init(Data(text.utf8))
  }

  private init?(loose value: Any) {
    switch value {
    case is NSNull: self = .null
    case let value as String: self = .string(value)
    case let value as NSNumber:
      if CFGetTypeID(value) == CFBooleanGetTypeID() {
        self = .bool(value.boolValue)
      } else if !CFNumberIsFloatType(value), let whole = Int64(exactly: value) {
        self = .int(whole)
      } else {
        self = .double(value.doubleValue)
      }
    case let values as [Any]:
      self = .array(values.compactMap(Json.init(loose:)))
    case let values as [String: Any]:
      var object = JsonObject()
      for key in values.keys.sorted() { object[key] = values[key].flatMap(Json.init(loose:)) }
      self = .object(object)
    default: return nil
    }
  }
}

// MARK: - Values of the app

extension Json {
  /// Nil for a number that JSON does not have. In an object such a value is
  /// left out, in a list it is null, so the others keep their places.
  init?(_ value: AdtoValue) {
    switch value {
    case .string(let value): self = .string(value)
    case .int(let value): self = .int(Int64(value))
    case .double(let value):
      guard value.isFinite else { return nil }
      self = .double(value)
    case .bool(let value): self = .bool(value)
    case .date(let value): self = .string(IsoTime.text(value))
    case .array(let values): self = .array(values.map { Json($0) ?? .null })
    case .object(let values): self = .object(JsonObject(values))
    case .null: self = .null
    }
  }
}

extension JsonObject {
  init(_ values: [String: AdtoValue]) {
    for key in values.keys.sorted() { self[key] = values[key].flatMap(Json.init) }
  }
}

extension AdtoValue {
  init(_ value: Json) {
    switch value {
    case .null: self = .null
    case .bool(let value): self = .bool(value)
    case .int(let value): self = .int(Int(value))
    case .double(let value): self = .double(value)
    case .string(let value): self = .string(value)
    case .array(let values): self = .array(values.map(AdtoValue.init))
    case .object(let object): self = .object(object.values)
    }
  }
}

extension JsonObject {
  var values: [String: AdtoValue] {
    Dictionary(pairs.map { ($0.key, AdtoValue($0.value)) }) { _, last in last }
  }
}
