import Foundation

/// The parts of a link, read as the other AdTo SDKs read them. `URL` and
/// `URLComponents` read some links differently from one iOS version to the next.
struct UrlParts: Sendable, Equatable {
  /// In lower case.
  let scheme: String
  /// In lower case, without a user and a port.
  let host: String
  /// Decoded. A slash at the end makes an empty last segment.
  let pathSegments: [String]
  /// As it is written.
  let rawQuery: String
  let fragment: String

  /// Nil when it does not start with a scheme.
  init?(_ url: String) {
    var rest = url[...]
    fragment = Self.cut(&rest, after: "#") ?? ""
    rawQuery = Self.cut(&rest, after: "?") ?? ""

    guard let colon = rest.firstIndex(of: ":") else { return nil }
    let scheme = rest[..<colon]
    guard let first = scheme.first, first.isASCII, first.isLetter,
      scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
    else { return nil }
    self.scheme = scheme.lowercased()
    rest = rest[rest.index(after: colon)...]

    var authority: Substring = ""
    if rest.hasPrefix("//") {
      rest = rest.dropFirst(2)
      let end = rest.firstIndex(of: "/") ?? rest.endIndex
      authority = rest[..<end]
      rest = rest[end...]
    }
    if let at = authority.lastIndex(of: "@") { authority = authority[authority.index(after: at)...] }
    if authority.hasPrefix("["), let end = authority.firstIndex(of: "]") {
      authority = authority[authority.index(after: authority.startIndex)..<end]
    } else if let port = authority.lastIndex(of: ":") {
      authority = authority[..<port]
    }
    host = authority.lowercased()

    if rest.hasPrefix("/") { rest = rest.dropFirst() }
    pathSegments =
      rest.isEmpty
      ? [] : rest.split(separator: "/", omittingEmptySubsequences: false).map { Self.decoded($0, plusIsSpace: false) }
  }

  /// The part after the first `mark`, which is taken off `text`.
  private static func cut(_ text: inout Substring, after mark: Character) -> String? {
    guard let place = text.firstIndex(of: mark) else { return nil }
    defer { text = text[..<place] }
    return String(text[text.index(after: place)...])
  }

  /// Decoded, in order, with every repeat.
  var queryPairs: [(key: String, value: String)] {
    rawQuery.split(separator: "&").map { pair in
      let sign = pair.firstIndex(of: "=")
      let key = Self.decoded(pair[..<(sign ?? pair.endIndex)], plusIsSpace: true)
      let value = sign.map { Self.decoded(pair[pair.index(after: $0)...], plusIsSpace: true) }
      return (key, value ?? "")
    }
  }

  /// Of a key that is there twice, the last value.
  func query(_ key: String) -> String? {
    queryPairs.last { $0.key == key }?.value
  }

  /// A `%` that starts no valid code stays as it is, and so does a text whose
  /// codes are not UTF-8.
  private static func decoded(_ text: Substring, plusIsSpace: Bool) -> String {
    let text = plusIsSpace ? text.replacingOccurrences(of: "+", with: " ") : String(text)
    guard text.contains("%") else { return text }
    let bytes = Array(text.utf8)
    var decoded: [UInt8] = []
    var index = 0
    while index < bytes.count {
      if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count, let high = hex(bytes[index + 1]),
        let low = hex(bytes[index + 2])
      {
        decoded.append(high << 4 | low)
        index += 3
      } else {
        decoded.append(bytes[index])
        index += 1
      }
    }
    return String(validating: decoded) ?? text
  }

  private static func hex(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
    default: nil
    }
  }
}

extension String {
  /// `String(validating:as:)` needs iOS 18.
  fileprivate init?(validating bytes: [UInt8]) {
    guard let text = String(bytes: bytes, encoding: .utf8) else { return nil }
    self = text
  }
}

/// Text for a URL, encoded as the other AdTo SDKs do it.
enum UrlText {
  /// For one part of a path.
  static func component(_ text: String) -> String {
    encoded(text, alsoPlain: "-_.!~*'()")
  }

  /// For a value in a query. A space becomes `+`.
  static func queryComponent(_ text: String) -> String {
    encoded(text, alsoPlain: "-_.~ ").replacingOccurrences(of: " ", with: "+")
  }

  private static func encoded(_ text: String, alsoPlain: String) -> String {
    var plain = CharacterSet(charactersIn: "a"..."z")
    plain.insert(charactersIn: "A"..."Z")
    plain.insert(charactersIn: "0"..."9")
    plain.insert(charactersIn: alsoPlain)
    return text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
  }
}
