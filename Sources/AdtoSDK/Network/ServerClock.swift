import Foundation

/// How far the phone's clock is from the server's, learned from the answers of
/// the server.
///
/// The server refuses a request that was signed more than 30 minutes off, and a
/// phone can be set to any time. So requests are signed on the server's time,
/// and the times of events are moved to it when they are sent. Everything else
/// uses the phone's clock. The gap is not saved: each launch learns it again.
///
/// Part of `Core`, so only the line touches it.
final class ServerClock {
  /// A smaller gap is none: `Date` has no fractions, and the answer was on its
  /// way for a while.
  static let minGapMs: Int64 = 60_000
  /// No phone is two hundred years off. A larger noted gap is from a damaged
  /// file.
  static let maxNotedGapMs: Int64 = 200 * 366 * 86_400_000

  /// In a queued event: the gap that was known when it was queued. Never sent.
  static let eventGapKey = "_adto_clock_gap_ms"
  /// In a queued event: the gap that was known when the link in its `open_at`
  /// opened the app. Never sent.
  static let openGapKey = "_adto_open_clock_gap_ms"

  private let clock: any Clock

  /// The server's time minus the phone's.
  private(set) var offsetMs: Int64 = 0
  /// An answer in this process told the time.
  private(set) var isKnown = false

  init(clock: any Clock) {
    self.clock = clock
  }

  /// The time on the server's clock, as far as the phone knows it.
  var nowMs: Int64 { clock.wallMs() + offsetMs }

  /// - Parameter headers: of any answer. One without a request id is not from
  ///   the server but from something in between, and is ignored.
  func observe(_ headers: [String: String]) {
    guard headers["x-request-id"] != nil, let serverMs = headers["date"].flatMap(HttpDate.ms) else { return }
    let gap = serverMs - clock.wallMs()
    offsetMs = abs(gap) >= Self.minGapMs ? gap : 0
    isKnown = true
  }

  /// What to note on something that happens now. Nil while the time is not known.
  var gapToRecordMs: Int64? { isKnown ? offsetMs : nil }

  /// A queued event as it is sent: without the SDK's own notes, and with its
  /// times on the server's clock. Each moves by the gap that was known when it
  /// was written down, or by today's when none was. While no answer has told the
  /// time, the request is signed on the phone's clock too, and nothing moves.
  func eventToSend(_ event: JsonObject) -> JsonObject {
    var sent = event
    sent[Self.eventGapKey] = nil
    sent[Self.openGapKey] = nil
    guard isKnown else { return sent }
    for (time, gap) in [("client_timestamp", Self.eventGapKey), ("open_at", Self.openGapKey)] {
      guard let value = event[time]?.string else { continue }
      let noted = event[gap]?.int.flatMap { (-Self.maxNotedGapMs...Self.maxNotedGapMs).contains($0) ? $0 : nil }
      sent[time] = .string(Self.moved(value, byMs: noted ?? offsetMs))
    }
    return sent
  }

  /// A text that is no time stays as it is, and so does one that does not move.
  static func moved(_ time: String, byMs ms: Int64) -> String {
    guard ms != 0, let old = IsoTime.ms(time) else { return time }
    let (new, isTooFar) = old.addingReportingOverflow(ms)
    return isTooFar ? time : IsoTime.text(ms: new)
  }

  /// The server refused the request because of its time.
  static func isRefusal(_ response: HttpResponse) -> Bool {
    guard response.status == 401 else { return false }
    return Json(response.body)?.object?["error"]?.object?["code"]?.string == "stale_timestamp"
  }
}
