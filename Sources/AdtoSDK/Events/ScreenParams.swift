/// What a screen view can carry. A screen is reported often, so it takes short
/// values only.
enum ScreenParams {
  /// The server keeps no longer name.
  static let maxNameLength = 200
  static let maxTextLength = 256

  /// - Returns: nil when nothing is left of it.
  static func name(_ name: String) -> String? {
    let isSpace = { (scalar: Unicode.Scalar) in scalar.properties.isWhitespace || scalar == "\u{FEFF}" }
    let start = name.unicodeScalars.drop(while: isSpace)
    guard let last = start.lastIndex(where: { !isSpace($0) }) else { return nil }
    return cut(String(start[...last]), to: maxNameLength)
  }

  /// Texts, numbers and yes or no. Everything else is left out.
  ///
  /// - Returns: nil when nothing is left.
  static func json(_ params: [String: AdtoValue]) -> JsonObject? {
    let pairs = params.compactMap { key, value -> (key: String, value: Json)? in
      switch value {
      case .string(let text): (key, .string(cut(text, to: maxTextLength)))
      case .int, .double, .bool: Json(value).map { (key, $0) }
      case .date, .array, .object, .null: nil
      }
    }
    return pairs.isEmpty ? nil : JsonObject(pairs: pairs.sorted { $0.key < $1.key })
  }

  /// Counted as the server and the other AdTo SDKs do, in UTF-16. A sign that needs
  /// two of them is kept whole or left out.
  private static func cut(_ text: String, to length: Int) -> String {
    var left = length
    let kept = text.unicodeScalars.prefix { scalar in
      left -= UTF16.width(scalar)
      return left >= 0
    }
    return String(kept)
  }
}
