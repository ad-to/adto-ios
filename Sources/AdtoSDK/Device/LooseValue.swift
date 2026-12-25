import Foundation

/// Reads single values out of the untyped dictionaries that iOS and the shared
/// files return. A missing, empty or wrong value is nil, never a crash.
enum LooseValue {
  static func text(_ value: Any?) -> String? {
    guard let text = value as? String else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// Milliseconds since 1970, from a number or a text with a whole number.
  /// Zero and less are not a date the SDK can use.
  static func epochMs(_ value: Any?) -> Int64? {
    if let text = text(value) { return positive(Int64(text)) }
    // Every Swift number becomes an NSNumber, but so does a Bool.
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return wholeMs(number.doubleValue)
  }

  static func epochMs(_ date: Date?) -> Int64? {
    guard let date else { return nil }
    return wholeMs(date.timeIntervalSince1970 * 1000)
  }

  /// `exactly:` because a plain conversion crashes on NaN, on infinity and on
  /// numbers that don't fit.
  private static func wholeMs(_ value: Double) -> Int64? {
    positive(Int64(exactly: value.rounded(.towardZero)))
  }

  private static func positive(_ value: Int64?) -> Int64? {
    guard let value, value > 0 else { return nil }
    return value
  }
}
