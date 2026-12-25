/// The app's data of an event, as JSON can carry it. No value of the app may lose
/// the rest of the event or stop the SDK, so this leaves out what can't be sent:
/// a number that JSON does not have, a list that is too long and what is nested
/// too deep. In a list such a value becomes null, so the others keep their places.
struct EventMetadata {
  /// How many objects and lists can be around a value, the data itself included.
  static let maxDepth = 32
  /// Even a list of zeros with more items does not fit into an event.
  static let maxListItems = 16 * 1_024

  private struct TooLarge: Error {}

  /// How long the text of the values so far is at least. A list that has itself
  /// many times in it is small in the memory of the app and endless as text, so
  /// the work has to end at the limit, not after it.
  private var bytes = 0

  /// - Returns: nil when it is larger than an event can be.
  static func json(_ data: [String: AdtoValue]) -> JsonObject? {
    var metadata = EventMetadata()
    return try? metadata.object(data, depth: 1)
  }

  private mutating func count(_ more: Int) throws {
    bytes += more
    if bytes > EventQueue.maxEventBytes { throw TooLarge() }
  }

  /// - Parameter depth: how many objects and lists are around its values.
  private mutating func object(_ values: [String: AdtoValue], depth: Int) throws -> JsonObject {
    var pairs: [(key: String, value: Json)] = []
    for (key, value) in values {
      guard let value = try json(value, depth: depth) else { continue }
      // With its quotes and the colon.
      try count(key.utf8.count + 3)
      pairs.append((key, value))
    }
    return JsonObject(pairs: pairs.sorted { $0.key < $1.key })
  }

  /// - Returns: nil for a value that is left out.
  private mutating func json(_ value: AdtoValue, depth: Int) throws -> Json? {
    guard depth <= Self.maxDepth else { return nil }
    switch value {
    case .array(let values):
      guard values.count <= Self.maxListItems else { return nil }
      return .array(
        try values.map { value in
          try count(1)
          return try json(value, depth: depth + 1) ?? .null
        })
    case .object(let values):
      try count(2)
      return .object(try object(values, depth: depth + 1))
    case .string(let text):
      try count(text.utf8.count + 2)
      return .string(text)
    default:
      return Json(value)
    }
  }
}
