import Foundation

/// When a request is worth sending again.
enum RetryPolicy {
  enum Decision: Sendable {
    /// It may work in a moment.
    case retryNow
    /// The same request would be refused again. The next launch tries once more,
    /// and by then the app may have a fix.
    case retryLater
    case done
  }

  /// - Parameter status: of the answer to an install. Nil: there was no answer.
  static func install(status: Int?) -> Decision {
    guard let status else { return .retryNow }
    switch status {
    case 200..<300: return .done
    case 408, 429, 500...: return .retryNow
    default: return .retryLater
    }
  }

  /// Whether a refused batch of events is thrown away. One that the server will
  /// never take must not hold up all later ones. A wrong key, a timeout and
  /// "too many requests" are not the fault of the events.
  static func dropsEvents(status: Int) -> Bool {
    (400..<500).contains(status) && ![401, 408, 429].contains(status)
  }

  /// One second, doubled with each try, times a random part between a half and
  /// one, so that many phones do not come back at the same moment.
  ///
  /// - Parameter attempt: the first is 1.
  /// - Parameter random: from 0 to 1, without 1.
  static func backoffMs(
    attempt: Int, baseMs: Int64 = 1_000, maxMs: Int64 = 60_000, random: Double = .random(in: 0..<1)
  ) -> Int64 {
    let doublings = min(max(attempt - 1, 0), 20)
    let delay = Double(baseMs) * Double(1 << doublings) * (0.5 + random / 2)
    return min(Int64(delay.rounded()), maxMs)
  }

  /// A wait that the server asks for is a day at most.
  static let maxRetryAfterMs: Int64 = 24 * 3_600_000

  /// A `Retry-After` header as a wait: seconds or a date. Nil when there is none
  /// or it can't be read, 0 for a time that is over.
  static func retryAfterMs(_ header: String?, nowMs: Int64) -> Int64? {
    guard let header = header?.trimmingCharacters(in: .whitespaces), !header.isEmpty else { return nil }
    if header.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) {
      // Nil: more digits than a number can have.
      return min(Int64(header) ?? .max, maxRetryAfterMs / 1_000) * 1_000
    }
    return HttpDate.ms(header).map { min(max(0, $0 - nowMs), maxRetryAfterMs) }
  }
}
