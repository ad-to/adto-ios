import Foundation

/// The date in HTTP headers, such as `Sun, 06 Nov 1994 08:49:37 GMT`. The two
/// older forms are not read: no server that the SDK talks to sends them.
enum HttpDate {
  private static let days: Set<Substring> = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
  private static let months: [Substring] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
  ]

  static func ms(_ text: String) -> Int64? {
    let parts = text.trimmingCharacters(in: .whitespaces).split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 6, parts[0].last == ",", days.contains(parts[0].dropLast()), parts[5] == "GMT",
      let month = months.firstIndex(of: parts[2]), parts[4].count == 8
    else { return nil }
    let number = String(month + 1)
    // The rest is checked there, days of the month included.
    return IsoTime.ms("\(parts[3])-\(month < 9 ? "0" : "")\(number)-\(parts[1])T\(parts[4])Z")
  }
}
