import Foundation

/// Times as text. The parsers of iOS don't read all of what the AdTo SDKs have
/// written: three or six digits of a second, and in some files the time of the
/// phone's own zone without saying so.
enum IsoTime {
  /// Such as `2026-12-25T10:11:12.123Z`.
  static func text(ms: Int64) -> String {
    let (day, inDay) = ms.quotientAndRemainder(dividingBy: dayMs, floor: ())
    let date = civil(day: day)
    let year = date.year >= 0 && date.year <= 9999 ? pad(date.year, 4) : String(date.year)
    return "\(year)-\(pad(date.month, 2))-\(pad(date.day, 2))"
      + "T\(pad(inDay / 3_600_000, 2)):\(pad(inDay / 60_000 % 60, 2)):\(pad(inDay / 1000 % 60, 2))"
      + ".\(pad(inDay % 1000, 3))Z"
  }

  static func text(_ date: Date) -> String {
    text(ms: ms(date))
  }

  /// The day in UTC, such as `2026-12-25`.
  static func day(ms: Int64) -> String {
    String(text(ms: ms).prefix { $0 != "T" })
  }

  /// Rounded, because a `Date` holds a time only nearly. A date far outside
  /// what a clock can show becomes the nearest one it can.
  static func ms(_ date: Date) -> Int64 {
    let ms = (date.timeIntervalSince1970 * 1000).rounded()
    guard ms.isFinite else { return 0 }
    // The years 0 and 9999.
    return Int64(min(max(ms, -62_167_219_200_000), 253_402_300_799_999))
  }

  static func date(ms: Int64) -> Date {
    Date(timeIntervalSince1970: Double(ms) / 1000)
  }

  static func date(_ text: String?) -> Date? {
    text.flatMap { ms($0) }.map(date(ms:))
  }

  /// Reads a date, or a date and a time with 0 to 9 digits after the second,
  /// and `Z`, an offset or no zone.
  ///
  /// - Parameter zone: the zone of a text that names none.
  static func ms(_ text: String, zone: TimeZone = .current) -> Int64? {
    var reader = Reader(text)
    guard let year = reader.number(digits: 4), reader.skip("-"),
      let month = reader.number(digits: 2), reader.skip("-"),
      let day = reader.number(digits: 2),
      (1...12).contains(month), (1...daysIn(month, year)).contains(day)
    else { return nil }

    var time: Int64 = 0
    var offset: Int64?
    if !reader.isAtEnd {
      guard reader.skip("T") || reader.skip("t") || reader.skip(" "),
        let hour = reader.number(digits: 2), hour < 24, reader.skip(":"),
        let minute = reader.number(digits: 2), minute < 60
      else { return nil }
      time = hour * 3_600_000 + minute * 60_000
      if reader.skip(":") {
        guard let second = reader.number(digits: 2), second < 60 else { return nil }
        time += second * 1000
        if reader.skip(".") || reader.skip(",") {
          guard let fraction = reader.fractionMs() else { return nil }
          time += fraction
        }
      }
      guard reader.zone(into: &offset), reader.isAtEnd else { return nil }
    }
    let wall = self.day(year: year, month: month, day: day) * dayMs + time
    if let offset { return wall - offset }
    return wall - localOffsetMs(wall: wall, zone)
  }

  /// The offset at that time on the zone's own clock.
  private static func localOffsetMs(wall: Int64, _ zone: TimeZone) -> Int64 {
    func offset(_ utc: Int64) -> Int64 { Int64(zone.secondsFromGMT(for: date(ms: utc))) * 1000 }
    // Right except for a time next to a change of the clocks; there the second
    // look decides.
    let near = offset(wall - offset(wall))
    return near == offset(wall - near) ? near : offset(wall)
  }

  // MARK: - The calendar, in days since 1970

  private static let dayMs: Int64 = 86_400_000

  /// http://howardhinnant.github.io/date_algorithms.html
  static func day(year: Int64, month: Int64, day: Int64) -> Int64 {
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yearOfEra = y - era * 400
    let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
    return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
  }

  private static func civil(day: Int64) -> (year: Int64, month: Int64, day: Int64) {
    let z = day + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let dayOfEra = z - era * 146_097
    let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let shifted = (5 * dayOfYear + 2) / 153
    let month = shifted < 10 ? shifted + 3 : shifted - 9
    return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, dayOfYear - (153 * shifted + 2) / 5 + 1)
  }

  private static func daysIn(_ month: Int64, _ year: Int64) -> Int64 {
    if month == 2 { return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28 }
    return [4, 6, 9, 11].contains(month) ? 30 : 31
  }

  private static func pad(_ number: Int64, _ digits: Int) -> String {
    let text = String(number)
    return String(repeating: "0", count: max(0, digits - text.count)) + text
  }

  private struct Reader {
    private var rest: Substring.UTF8View

    init(_ text: String) {
      rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines)).utf8
    }

    var isAtEnd: Bool { rest.isEmpty }

    mutating func skip(_ character: Unicode.Scalar) -> Bool {
      guard rest.first == UInt8(ascii: character) else { return false }
      rest.removeFirst()
      return true
    }

    private mutating func digit() -> Int64? {
      guard let byte = rest.first, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
      rest.removeFirst()
      return Int64(byte - UInt8(ascii: "0"))
    }

    mutating func number(digits: Int) -> Int64? {
      var number: Int64 = 0
      for _ in 0..<digits {
        guard let digit = digit() else { return nil }
        number = number * 10 + digit
      }
      return number
    }

    /// One to nine digits. What is smaller than a millisecond is cut off.
    mutating func fractionMs() -> Int64? {
      var count = 0
      var ms: Int64 = 0
      while let digit = digit() {
        count += 1
        if count <= 3 { ms = ms * 10 + digit }
      }
      guard (1...9).contains(count) else { return nil }
      for _ in 0..<max(0, 3 - count) { ms *= 10 }
      return ms
    }

    /// `Z`, `+02:00`, `+0200`, `+02`, or nothing, which leaves `offset` nil.
    mutating func zone(into offset: inout Int64?) -> Bool {
      if isAtEnd { return true }
      if skip("Z") || skip("z") {
        offset = 0
        return true
      }
      let sign: Int64
      if skip("+") { sign = 1 } else if skip("-") { sign = -1 } else { return false }
      guard let hour = number(digits: 2), hour < 24 else { return false }
      var minute: Int64 = 0
      if !isAtEnd {
        _ = skip(":")
        guard let read = number(digits: 2), read < 60 else { return false }
        minute = read
      }
      offset = sign * (hour * 3_600_000 + minute * 60_000)
      return true
    }
  }
}

extension Int64 {
  /// Rounds down, also for times before 1970.
  fileprivate func quotientAndRemainder(dividingBy other: Int64, floor: Void) -> (Int64, Int64) {
    let (quotient, remainder) = quotientAndRemainder(dividingBy: other)
    return remainder < 0 ? (quotient - 1, remainder + other) : (quotient, remainder)
  }
}
