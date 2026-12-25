import Foundation

/// A value in the data of an event or a link. Literals work as they are:
///
/// ```swift
/// Adto.shared.trackEvent("signup", data: ["plan": "pro", "seats": 3, "price": .double(price)])
/// ```
public enum AdtoValue: Sendable, Equatable {
  case string(String)
  case int(Int)
  case double(Double)
  case bool(Bool)
  /// Sent as text, such as `2026-12-25T10:11:12.123Z`.
  case date(Date)
  case array([AdtoValue])
  case object([String: AdtoValue])
  case null
}

extension AdtoValue: ExpressibleByStringLiteral {
  public init(stringLiteral value: String) { self = .string(value) }
}

extension AdtoValue: ExpressibleByIntegerLiteral {
  public init(integerLiteral value: Int) { self = .int(value) }
}

extension AdtoValue: ExpressibleByFloatLiteral {
  public init(floatLiteral value: Double) { self = .double(value) }
}

extension AdtoValue: ExpressibleByBooleanLiteral {
  public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension AdtoValue: ExpressibleByNilLiteral {
  public init(nilLiteral: ()) { self = .null }
}

extension AdtoValue: ExpressibleByArrayLiteral {
  public init(arrayLiteral elements: AdtoValue...) { self = .array(elements) }
}

extension AdtoValue: ExpressibleByDictionaryLiteral {
  /// Of a key that is there twice, the last value counts.
  public init(dictionaryLiteral elements: (String, AdtoValue)...) {
    self = .object(Dictionary(elements) { _, last in last })
  }
}
