import Foundation

/// How far the registration of this install is.
struct InstallState: Equatable, Sendable {
  enum Status: String, Sendable {
    /// A try is running, or the app was closed during one.
    case pending
    /// The server has the install.
    case tracked
    case failed
    /// Too old to try again.
    case abandoned
  }

  var status: Status
  /// The same in every try, so the server counts the install once also when it has
  /// a request whose answer never came.
  var attemptID: String
  /// How many tries there were. 0 when the install starts again and has none yet.
  var attempt: Int64
  /// When the first try began.
  var createdAtMs: Int64
  var attemptedAtMs: Int64?
  var trackedAtMs: Int64?
  var lastAttemptAtMs: Int64?
  /// As it was saved. See `InstallFailure.init(saved:)`.
  var lastError: String?
  var installID: String?
  /// When the app's Documents folder was made. Another one means that the file came
  /// with a backup of another install.
  var documentsCreatedMs: Int64?
  // iOS has no store referrer. The fields are for the other SDKs, which read this
  // file too.
  var isReferrerClaimed = false
  var referrerStatus: String?
  var referrerLaunches: Int64 = 0
  var isReferrerSent = false
  /// The server has the Apple Ads token.
  var isAppleAdsClaimed = false
  /// A new install whose Apple Ads token the server is not known to have. When the app does
  /// not name the token itself, only such an install sends it. Set once, in the write that
  /// starts its first try, kept over tries and launches, and settled when the registration
  /// ends. Nothing else sets it, so the file of an older version, an update and an install
  /// that the server lost never have it.
  var isAppleAdsOwed = false
  /// Whether Apple's reports about ads were begun for this install. Nil: it is not surely new.
  var appleAdReports: AppleAdReports.State?
  /// The domain and the code of the error with which iOS answered.
  var appleAdReportsError: String?
  /// The id that the server no longer knew. This registration replaces it.
  var recoveredFrom: String?
}

extension InstallState {
  static let version: Int64 = 2

  /// Nil when something is missing without which the file says nothing.
  init?(_ json: JsonObject) {
    guard json["v"]?.int == Self.version, let status = json["status"]?.string.flatMap(Status.init),
      let attemptID = json["install_attempt_id"]?.string, !attemptID.isEmpty,
      let createdAtMs = json["created_at"]?.string.flatMap({ IsoTime.ms($0) })
    else { return nil }
    func time(_ key: String) -> Int64? { json[key]?.string.flatMap { IsoTime.ms($0) } }
    /// No real number is larger, and a damaged one must not overflow.
    func count(_ key: String) -> Int64? { json[key]?.int.map { min(max($0, 0), 1_000_000) } }
    self.init(
      status: status, attemptID: attemptID, attempt: count("attempt") ?? 1, createdAtMs: createdAtMs,
      attemptedAtMs: time("attempted_at"), trackedAtMs: time("tracked_at"), lastAttemptAtMs: time("last_attempt_at"),
      lastError: json["last_error"]?.string, installID: json["install_id"]?.string,
      documentsCreatedMs: json["package_first_install_ts"]?.int,
      isReferrerClaimed: json["referrer_claimed"]?.bool ?? false, referrerStatus: json["referrer_status"]?.string,
      referrerLaunches: count("referrer_launches") ?? 0, isReferrerSent: json["referrer_sent"]?.bool ?? false,
      isAppleAdsClaimed: json["asa_claimed"]?.bool ?? false, isAppleAdsOwed: json["asa_owed"]?.bool ?? false,
      appleAdReports: json["apple_ad_reports"]?.string.map { AppleAdReports.State(saved: $0) },
      appleAdReportsError: json["apple_ad_reports_error"]?.string,
      recoveredFrom: json["recovered_from"]?.string)
  }

  var json: JsonObject {
    func time(_ ms: Int64?) -> Json? { Json(ms.map { IsoTime.text(ms: $0) }) }
    return [
      "v": .int(Self.version),
      "status": .string(status.rawValue),
      "install_attempt_id": .string(attemptID),
      "attempt": .int(attempt),
      "created_at": time(createdAtMs),
      "attempted_at": time(attemptedAtMs),
      "tracked_at": time(trackedAtMs),
      "last_attempt_at": time(lastAttemptAtMs),
      "last_error": Json(lastError),
      "install_id": Json(installID),
      "package_first_install_ts": Json(documentsCreatedMs),
      "referrer_claimed": .bool(isReferrerClaimed),
      "referrer_status": Json(referrerStatus),
      "referrer_launches": .int(referrerLaunches),
      "referrer_sent": .bool(isReferrerSent),
      "asa_claimed": .bool(isAppleAdsClaimed),
      "asa_owed": isAppleAdsOwed ? .bool(true) : nil,
      "apple_ad_reports": Json(appleAdReports?.text),
      "apple_ad_reports_error": appleAdReportsError.map(Json.string),
      "recovered_from": Json(recoveredFrom),
      "plugin_version": .string(SDKVersion.current),
    ]
  }

  /// False only when both dates are known and differ.
  func isOfThisPhone(_ dates: InstallDates?) -> Bool {
    guard let documentsCreatedMs, let now = dates?.documentsCreatedMs else { return true }
    return documentsCreatedMs == now
  }

  /// No try will follow in any launch.
  func isSettled(nowMs: Int64) -> Bool {
    status == .tracked || (status == .abandoned && isTooOld(nowMs: nowMs))
  }

  fileprivate func isTooOld(nowMs: Int64) -> Bool { nowMs - createdAtMs >= InstallStateStore.maxAgeMs }
}

/// The file that says whether this install is registered. Every AdTo SDK reads and
/// writes it. Part of the install part, so only the line touches it.
final class InstallStateStore {
  enum Decision: Equatable {
    case start(InstallState)
    /// Another try may still be on its way: look again after this time.
    case inFlight(leftMs: Int64)
    case tracked
    case abandoned
  }

  /// The longest try ends within a minute. After this time a try without an end is
  /// one during which the app was closed.
  static let claimMs: Int64 = 90_000
  static let maxAgeMs: Int64 = 14 * 86_400_000

  private let files: any StateFiles

  /// As this process knows it. From the first try on it counts more than the file,
  /// which can be older when a write failed.
  private(set) var current: InstallState?

  init(files: any StateFiles) {
    self.files = files
  }

  /// What is saved, and nil also when the file is damaged or can't be read. Changes
  /// nothing.
  func saved() -> InstallState? {
    if let current { return current }
    guard let data = try? files.read(.install) else { return nil }
    return Json(data)?.object.flatMap { InstallState($0) }
  }

  private var hasFile: Bool {
    do { return try files.read(.install) != nil } catch { return true }
  }

  /// Decides about a try, and notes it when it starts.
  func begin(_ dates: InstallDates?, nowMs: Int64) -> Decision {
    let found = saved()
    guard var state = found, state.isOfThisPhone(dates) else {
      // A file that can't be read is a sign of an install that was here before.
      let hasNoTrace = found != nil || !hasFile
      var state = InstallState(
        status: .pending, attemptID: Self.newID(), attempt: 1, createdAtMs: nowMs, attemptedAtMs: nowMs,
        documentsCreatedMs: dates?.documentsCreatedMs, isAppleAdsOwed: hasNoTrace && InstallClassifier.isNew(dates),
        appleAdReports: hasNoTrace && InstallClassifier.isSurelyNew(dates) ? .open : nil)
      // The next launch must know of this try before it reads the token by default: on some
      // iOS versions only the first one may (`LateClaims.token`).
      if !save(state), state.isAppleAdsOwed {
        state.isAppleAdsOwed = false
        current = state
      }
      return .start(state)
    }
    current = state
    if state.status == .tracked { return .tracked }
    if state.status == .pending {
      if let attemptedAtMs = state.attemptedAtMs, case let ageMs = nowMs - attemptedAtMs, 0..<Self.claimMs ~= ageMs {
        return .inFlight(leftMs: Self.claimMs - ageMs)
      }
      state.lastError = InstallFailure.interrupted.text
    }
    if state.isTooOld(nowMs: nowMs) {
      if state.status != .abandoned {
        state.status = .abandoned
        state.lastAttemptAtMs = nowMs
        save(state)
      }
      return .abandoned
    }
    state.status = .pending
    state.attempt += 1
    state.attemptedAtMs = nowMs
    save(state)
    return .start(state)
  }

  /// The server has the install.
  ///
  /// - Parameter hasToken: with its Apple Ads token.
  /// - Parameter isTokenOpen: without it, or nobody knows, and the token was wanted. A new
  ///   install then still owes it.
  func registered(_ installID: String, hasToken: Bool = false, isTokenOpen: Bool = false, nowMs: Int64) {
    change { state in
      state.status = .tracked
      state.trackedAtMs = nowMs
      state.installID = installID
      state.lastError = nil
      state.isReferrerClaimed = true
      state.referrerStatus = InstallBody.referrerStatus
      if hasToken { state.isAppleAdsClaimed = true }
      if !isTokenOpen { state.isAppleAdsOwed = false }
    }
  }

  func failed(_ failure: InstallFailure, nowMs: Int64) {
    change { state in
      state.status = .failed
      state.lastAttemptAtMs = nowMs
      state.lastError = failure.text
    }
  }

  /// The next try registers the install anew and names the one that is lost.
  func startAgain(insteadOf lostID: String, nowMs: Int64) {
    let old = saved()
    save(
      InstallState(
        status: .failed, attemptID: Self.newID(), attempt: 0, createdAtMs: nowMs,
        documentsCreatedMs: old?.documentsCreatedMs, isReferrerClaimed: old?.isReferrerClaimed ?? false,
        referrerStatus: old?.referrerStatus, appleAdReports: old?.appleAdReports,
        appleAdReportsError: old?.appleAdReportsError, recoveredFrom: lostID))
  }

  /// Does nothing before the first try of this process.
  ///
  /// - Returns: whether it was saved.
  @discardableResult
  func change(_ change: (inout InstallState) -> Void) -> Bool {
    guard var state = current else { return false }
    change(&state)
    return save(state)
  }

  /// What can't be saved still counts in this process.
  ///
  /// - Returns: whether it was saved.
  @discardableResult
  private func save(_ state: InstallState) -> Bool {
    current = state
    do {
      try files.write(Json.object(state.json).data, to: .install)
      return true
    } catch {
      return false
    }
  }

  private static func newID() -> String { UUID().uuidString.lowercased() }
}
