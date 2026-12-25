/// iOS can hand the same tap to an app in two ways, to its scene and to SwiftUI.
/// The same address within ten seconds is one tap; after that it is a new one.
struct LinkDeduper {
  static let windowMs: Int64 = 10_000

  private var seenAtMs: [String: Int64] = [:]

  /// - Parameters:
  ///   - url: the whole address.
  ///   - nowMs: from `Clock.monoMs`, which the user can't change.
  /// - Returns: false for a repeat. A repeat does not make the window longer.
  mutating func isNew(_ url: String, nowMs: Int64) -> Bool {
    seenAtMs = seenAtMs.filter { nowMs - $0.value <= Self.windowMs }
    guard seenAtMs[url] == nil else { return false }
    seenAtMs[url] = nowMs
    return true
  }
}
