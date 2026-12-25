import Foundation

/// The link that last opened the app. Every later event names it, so the server
/// can credit what the link brought back.
struct LastOpen: Equatable, Sendable {
  var slug: String
  /// Only as the server writes them. See `isClickID`.
  var clickID: String?
  /// On the phone's clock.
  var openedAtMs: Int64
  /// `ServerClock.gapToRecordMs` at that moment.
  var clockGapMs: Int64?
}

extension LastOpen {
  /// The server refuses an event with a click id of another form.
  static func isClickID(_ text: String) -> Bool {
    (8...32).contains(text.utf8.count)
      && text.utf8.allSatisfy { byte in
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
          UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "-"):
          true
        default: false
        }
      }
  }

  fileprivate init?(_ json: JsonObject) {
    guard let slug = json["slug"]?.string, !slug.isEmpty,
      let openedAtMs = json["opened_at"]?.string.flatMap({ IsoTime.ms($0) })
    else { return nil }
    self.init(
      slug: slug, clickID: json["click_id"]?.string.flatMap { Self.isClickID($0) ? $0 : nil }, openedAtMs: openedAtMs,
      clockGapMs: json["clock_gap_ms"]?.int)
  }

  fileprivate var json: JsonObject {
    [
      "slug": .string(slug), "click_id": Json(clickID), "opened_at": .string(IsoTime.text(ms: openedAtMs)),
      "clock_gap_ms": Json(clockGapMs),
    ]
  }
}

/// What the SDK remembers from launch to launch: the app's choice about
/// collection, the customer, the install id, the last link and the last ping.
/// Part of `Core`, so only the line touches it.
///
/// A file that is there and can't be read, or that is damaged and names no
/// choice, may hold a no. Then collection is off, and the file stays as it is
/// until the app gives a new answer.
final class SdkStateStore {
  private let files: any StateFiles
  private let log: any Logger

  /// What the app last answered. Nil: nothing yet.
  private(set) var choice: Bool?
  /// Nobody knows what the app last answered.
  private(set) var isUnreadable = false
  /// The app said yes over a choice that could not be read. No later read of
  /// the file counts any more.
  private(set) var isAnswered = false

  private(set) var customerID: String?
  /// The values of the last `identify` that was queued, as one text.
  private(set) var lastIdentify: String?
  private(set) var lastOpen: LastOpen?
  private(set) var installID: String?
  /// The UTC day of the last ping that the server took, such as "2026-12-25".
  private(set) var pingDay: String?

  /// The file still names the customer although it says no.
  private var hasOldContext = false
  /// A customer logged out, and the file still names them.
  private var isLogoutPending = false
  /// The marker of a logout may be on the disk.
  private var mayHaveMarker = false

  init(files: any StateFiles, log: any Logger) {
    self.files = files
    self.log = log
  }

  /// A no, or a choice that may be one. Then nothing is kept for later.
  var isDenied: Bool { isUnreadable || choice == false }

  // MARK: - Reading

  /// Reads the files. Says in the log when that turns collection off, also
  /// without debug logging: the app would otherwise look for the reason in vain.
  func load() {
    switch read() {
    case .readable: break
    case .unreadable:
      log.warn(
        "Warning: the saved AdTo collection choice could not be read. "
          + "Collection is off until it can be read or setEnabled is called.")
    case .corrupt:
      log.warn(
        "Warning: the saved AdTo collection choice is corrupt. Collection is off until setEnabled is called.")
    }
  }

  /// Reads a choice again that could not be read before: iOS locks the files
  /// until the phone is unlocked for the first time.
  ///
  /// - Returns: true when it can be read now.
  func reload() -> Bool {
    isUnreadable && !isAnswered && read() == .readable
  }

  private enum Reading {
    case readable
    case unreadable
    case corrupt
  }

  private func read() -> Reading {
    // A marker that can't be read counts too, or a customer could come back.
    do { mayHaveMarker = try files.read(.logout) != nil } catch { mayHaveMarker = true }
    let isLoggedOut = mayHaveMarker || isLogoutPending
    let reading: Reading
    do {
      reading = try files.read(.sdkState).map { restore($0, isLoggedOut: isLoggedOut) } ?? .readable
    } catch {
      reading = .unreadable
    }
    isUnreadable = reading != .readable
    if !isUnreadable, isLoggedOut {
      // Without the customer who logged out.
      try? write()
    } else if isUnreadable, isLogoutPending {
      // It could not be written down when it happened.
      recordLogout()
    }
    return reading
  }

  private func restore(_ data: Data, isLoggedOut: Bool) -> Reading {
    guard let json = Json(data) else {
      guard let saved = Self.choice(inDamaged: String(decoding: data, as: UTF8.self)) else { return .corrupt }
      choice = saved
      hasOldContext = !saved
      return .readable
    }
    guard let state = json.object else { return .corrupt }
    if let saved = state["enabled"] {
      guard let saved = saved.bool else { return .corrupt }
      choice = saved
    }
    installID = state["install_id"]?.string
    pingDay = state["ping_day"]?.string
    if choice == false {
      hasOldContext = ["customer_id", "last_identify", "last_open"].contains { state[$0] != nil }
      return .readable
    }
    if !isLoggedOut {
      customerID = state["customer_id"]?.string
      lastIdentify = state["last_identify"]?.string
    }
    lastOpen = state["last_open"]?.object.flatMap(LastOpen.init)
    return .readable
  }

  /// The choice in a text that is not JSON. A write that was cut short keeps the
  /// start of what it wrote, and the choice comes first. Only the outer object
  /// counts: not a key inside another value or a string, and nothing after the
  /// object's end.
  static func choice(inDamaged text: String) -> Bool? {
    let isSpace = { (scalar: Unicode.Scalar) in scalar.properties.isWhitespace || scalar == "\u{FEFF}" }
    var rest = text.unicodeScalars[...].drop(while: isSpace)
    guard rest.first == "{" else { return nil }
    var depth = 0
    while let scalar = rest.popFirst() {
      switch scalar {
      case "{", "[": depth += 1
      case "}", "]":
        depth -= 1
        if depth == 0 { return nil }
      case "\"":
        var string = String.UnicodeScalarView()
        while let next = rest.popFirst(), next != "\"" {
          string.append(next)
          if next == "\\", let escaped = rest.popFirst() { string.append(escaped) }
        }
        guard depth == 1, String(string) == "enabled" else { continue }
        var value = rest.drop(while: isSpace)
        guard value.popFirst() == ":" else { continue }
        value = value.drop(while: isSpace)
        if value.starts(with: "true".unicodeScalars) { return true }
        if value.starts(with: "false".unicodeScalars) { return false }
      default: break
      }
    }
    return nil
  }

  // MARK: - The choice

  /// From here on no read of the file changes the choice.
  func answerUnreadable() {
    isAnswered = true
  }

  /// The choice counts at once, whether it can be saved or not. A no also
  /// forgets the customer and the last link.
  ///
  /// Throws only for a no, after a second try. Then it is noted that the
  /// customer logged out, so that the next launch, which finds the old choice,
  /// does not go on with them.
  func save(choice: Bool) throws {
    self.choice = choice
    isUnreadable = false
    guard !choice else {
      try? write()
      return
    }
    customerID = nil
    lastIdentify = nil
    lastOpen = nil
    do {
      try writeTwice()
    } catch {
      recordLogout()
      throw error
    }
  }

  /// Takes the customer out of a file that already said no.
  func clearOldContext() throws {
    if hasOldContext { try writeTwice() }
  }

  // MARK: - The rest

  /// Nil forgets them. When that can't be saved it is noted beside the file, which
  /// still names the customer. Does nothing under a no.
  ///
  /// - Parameter identifyKey: see `lastIdentify`.
  func setCustomer(_ id: String?, identifyKey: String? = nil) {
    guard !isDenied, (id, identifyKey) != (customerID, lastIdentify) else { return }
    customerID = id
    lastIdentify = identifyKey
    do { try write() } catch { if id == nil { recordLogout() } }
  }

  /// Notes a logout that the state file doesn't have: it can't be read and is left
  /// alone, or it can't be written. The next read that works does not bring the
  /// customer back.
  func recordLogout() {
    isLogoutPending = true
    mayHaveMarker = true
    try? files.write(Data("{}".utf8), to: .logout)
  }

  /// Does nothing under a no.
  func setLastOpen(_ open: LastOpen?) {
    guard !isDenied, open != lastOpen else { return }
    lastOpen = open
    save()
  }

  /// Also under a no: the answer to an install that was sent before it.
  func setInstallID(_ id: String?) {
    guard id != installID else { return }
    installID = id
    save()
  }

  func setPingDay(_ day: String) {
    guard day != pingDay else { return }
    pingDay = day
    save()
  }

  // MARK: - Writing

  /// What can't be saved still counts in this process.
  private func save() {
    // The file may hold a no that could not be read.
    if !isUnreadable { try? write() }
  }

  private func writeTwice() throws {
    do { try write() } catch { try write() }
  }

  /// Always all of it, so no write can undo another one.
  private func write() throws {
    let state: JsonObject = [
      // First, so that a file that was cut short is likely to have it.
      "enabled": Json(choice),
      "customer_id": Json(customerID),
      "install_id": Json(installID),
      "last_identify": Json(lastIdentify),
      "last_open": lastOpen.map { .object($0.json) },
      "ping_day": Json(pingDay),
    ]
    try files.write(Json.object(state).data, to: .sdkState)
    hasOldContext = false
    // The file no longer names a customer who logged out.
    isLogoutPending = false
    if mayHaveMarker, (try? files.delete(.logout)) != nil { mayHaveMarker = false }
  }
}
