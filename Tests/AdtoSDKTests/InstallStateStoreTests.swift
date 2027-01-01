import XCTest

@testable import AdtoSDK

/// The file that says whether this install is registered.
final class InstallStateStoreTests: XCTestCase {
  private static let day: Int64 = 86_400_000
  private static let start: Int64 = 1_798_200_000_000

  private let disk = FakeDisk()
  private lazy var store = InstallStateStore(files: disk)

  /// A new process.
  private func restart() { store = InstallStateStore(files: disk) }

  private func dates(_ documentsCreatedMs: Int64?) -> InstallDates {
    InstallDates(documentsCreatedMs: documentsCreatedMs)
  }

  private func begin(_ dates: InstallDates? = nil, afterMs: Int64 = 0) -> InstallStateStore.Decision {
    store.begin(dates, nowMs: Self.start + afterMs)
  }

  private func started(
    _ decision: InstallStateStore.Decision, file: StaticString = #filePath, line: UInt = #line
  ) throws -> InstallState {
    guard case .start(let state) = decision else {
      XCTFail("\(decision)", file: file, line: line)
      throw CancellationError()
    }
    return state
  }

  private func json() throws -> JsonObject { try XCTUnwrap(disk[.install].flatMap { Json($0)?.object }) }

  func testTheFirstLaunchStartsWithANewId() throws {
    let state = try started(begin(dates(1_000)))
    XCTAssertEqual(state.attempt, 1)
    XCTAssertEqual(state.status, .pending)
    let id = "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"
    XCTAssertNotNil(state.attemptID.range(of: id, options: .regularExpression))
    XCTAssertEqual(
      disk[.install],
      #"{"v":2,"status":"pending","install_attempt_id":"\#(state.attemptID)","attempt":1,"#
        + #""created_at":"2026-12-25T12:00:00.000Z","attempted_at":"2026-12-25T12:00:00.000Z","#
        + #""package_first_install_ts":1000,"referrer_claimed":false,"referrer_launches":0,"referrer_sent":false,"#
        + #""asa_claimed":false,"plugin_version":"\#(SDKVersion.current)"}"#)
    XCTAssertEqual(InstallState(try json()), state, "read back")
  }

  func testARegisteredInstallIsSkippedInLaterLaunches() throws {
    _ = begin()
    store.failed(.other, nowMs: Self.start)
    _ = begin()
    store.registered("install-9", nowMs: Self.start + 5)
    restart()
    XCTAssertEqual(begin(afterMs: 400 * Self.day), .tracked)
    let state = try XCTUnwrap(store.current)
    XCTAssertEqual(state.installID, "install-9")
    XCTAssertEqual(state.trackedAtMs, Self.start + 5)
    XCTAssertNil(state.lastError)
    XCTAssertTrue(state.isReferrerClaimed)
    XCTAssertEqual(state.referrerStatus, "not_android")
    XCTAssertFalse(state.isReferrerSent)
  }

  func testTheNextTryHasTheSameIdAndSaysWhatWentWrong() throws {
    let first = try started(begin())
    store.failed(.http(503, code: nil), nowMs: Self.start + 1_000)
    XCTAssertEqual(try json()["last_attempt_at"], .string("2026-12-25T12:00:01.000Z"))
    restart()
    let second = try started(begin(afterMs: 5_000))
    XCTAssertEqual(second.attempt, 2)
    XCTAssertEqual(second.attemptID, first.attemptID)
    XCTAssertEqual(second.lastError, "http_503")
    XCTAssertEqual(second.createdAtMs, Self.start, "when the first try began")
    XCTAssertEqual(second.attemptedAtMs, Self.start + 5_000)
    XCTAssertEqual(InstallState(try json()), second, "saved before the request")
  }

  func testATryWithoutAnEndIsOnItsWayForNinetySeconds() throws {
    _ = begin()
    restart()
    XCTAssertEqual(begin(afterMs: 30_000), .inFlight(leftMs: 60_000))
    XCTAssertEqual(begin(afterMs: 89_999), .inFlight(leftMs: 1))
    let next = try started(begin(afterMs: 90_000))
    XCTAssertEqual(next.attempt, 2)
    XCTAssertEqual(next.lastError, "interrupted")
  }

  func testAClockThatWentBackDoesNotHoldTheTry() throws {
    _ = begin()
    restart()
    let next = try started(begin(afterMs: -1))
    XCTAssertEqual(next.lastError, "interrupted")
  }

  func testTheInstallIsTriedUntilItIsFourteenDaysOld() throws {
    _ = begin()
    for attempt in 2...30 {
      let ms = Int64(attempt) * 3_600_000
      store.failed(.transport(.timeout), nowMs: Self.start + ms)
      restart()
      XCTAssertEqual(try started(begin(afterMs: ms)).attempt, Int64(attempt))
    }
    store.failed(.transport(.timeout), nowMs: Self.start)
    XCTAssertEqual(try started(begin(afterMs: 14 * Self.day - 1)).attempt, 31)
    store.failed(.transport(.timeout), nowMs: Self.start)
    restart()
    XCTAssertEqual(begin(afterMs: 14 * Self.day), .abandoned)
    XCTAssertEqual(try json()["status"], .string("abandoned"))
    XCTAssertEqual(try json()["last_error"], .string("timeout"))
    restart()
    disk.forgetOperations()
    XCTAssertEqual(begin(afterMs: 15 * Self.day), .abandoned)
    XCTAssertEqual(disk.operations, [.read(.install)], "nothing to write")
  }

  func testATryThatEndedWithTheAppIsGivenUpAfterFourteenDaysToo() {
    disk[.install] = SavedInstall.text("pending", agoMs: 14 * Self.day)
    XCTAssertEqual(begin(), .abandoned)
    XCTAssertEqual(store.current?.lastError, "interrupted")
  }

  /// Older versions of the Flutter SDK gave up after ten tries.
  func testAnInstallThatAnOlderSDKGaveUpIsTriedAgain() throws {
    let error = "AdtoError: Failed to log app install: request timed out"
    disk[.install] = SavedInstall.text(
      "abandoned", agoMs: 2 * Self.day, ["attempt": .int(10), "last_error": .string(error)])
    let state = try started(begin())
    XCTAssertEqual(state.attempt, 11)
    XCTAssertEqual(state.attemptID, SavedInstall.attemptID)
    XCTAssertEqual(state.lastError, error)
  }

  func testAFileOfAnotherInstallDoesNotCount() throws {
    _ = begin(dates(1_000))
    store.registered("old", nowMs: Self.start)
    restart()
    let state = try started(begin(dates(2_000)))
    XCTAssertEqual(state.attempt, 1)
    XCTAssertNil(state.installID)
    XCTAssertEqual(state.documentsCreatedMs, 2_000)
    XCTAssertFalse(state.isReferrerClaimed)
  }

  func testAnUnknownDateKeepsTheFile() {
    _ = begin(dates(1_000))
    store.registered("old", nowMs: Self.start)
    for unknown in [nil, dates(nil)] {
      restart()
      XCTAssertEqual(begin(unknown), .tracked)
    }
    disk[.install] = SavedInstall.text("tracked", agoMs: 0)
    restart()
    XCTAssertEqual(begin(dates(1_000)), .tracked)
  }

  func testAFileThatSaysNothingIsLikeNone() throws {
    let time = #""created_at":"2026-12-25T12:00:00Z""#
    for text in [
      "", "not json", "[]", #"{"status":"tracked","tracked_at":"2026-01-01T00:00:00Z"}"#,
      #"{"v":1,"status":"tracked","install_attempt_id":"a",\#(time)}"#,
      #"{"v":2,"status":"new","install_attempt_id":"a",\#(time)}"#, #"{"v":2,"status":"tracked",\#(time)}"#,
      #"{"v":2,"status":"tracked","install_attempt_id":"",\#(time)}"#,
      #"{"v":2,"status":"tracked","install_attempt_id":"a"}"#,
      #"{"v":2,"status":"tracked","install_attempt_id":"a","created_at":"soon"}"#,
    ] {
      disk[.install] = text
      restart()
      XCTAssertNil(store.saved(), text)
      XCTAssertEqual(try started(begin()).attempt, 1, text)
    }
    disk[.install] = SavedInstall.text("tracked", agoMs: 0)
    disk.failReads(of: .install)
    restart()
    XCTAssertNil(store.saved())
    XCTAssertEqual(try started(begin()).attempt, 1)
  }

  func testStrangeNumbersDoNoHarm() throws {
    disk[.install] = SavedInstall.text("failed", agoMs: 0, ["attempt": .int(.max), "referrer_launches": .int(-4)])
    let state = try started(begin())
    XCTAssertEqual(state.attempt, 1_000_001)
    XCTAssertEqual(state.referrerLaunches, 0)
    for time in ["0000-01-01T00:00:00Z", "9999-12-31T23:59:59Z"] {
      disk[.install] = SavedInstall.text(
        "failed", agoMs: 0, ["created_at": .string(time), "attempted_at": .string(time)])
      restart()
      _ = begin()
    }
  }

  // MARK: - The Apple Ads token that a new install owes

  private static let new = InstallDates(executableCreatedMs: 1_000 - 3 * day, libraryCreatedMs: 1_000)

  /// Stricter than for the token, because the call can't be taken back.
  func testTheReportsOfAppleAreOpenOnlyForAnInstallThatIsSurelyNew() throws {
    let hour: Int64 = 3_600_000
    let start = 5 * Self.day
    let cases: [(executable: Int64?, library: Int64?, documents: Int64?, isOpen: Bool, isOwed: Bool)] = [
      (-3 * Self.day, 0, 0, true, true), (hour, 0, 0, true, true), (hour + 1, 0, 0, false, true),
      (Self.day, 0, 0, false, true), (0, 0, -hour, true, true), (0, 0, -hour - 1, false, true),
      (0, -hour - 1, 0, false, true), (0, 0, nil, false, true), (nil, 0, 0, false, false), (0, nil, 0, false, false),
    ]
    for item in cases {
      func ms(_ ms: Int64?) -> Int64? { ms.map { start + $0 } }
      disk[.install] = nil
      restart()
      _ = try started(
        begin(
          InstallDates(
            executableCreatedMs: ms(item.executable), libraryCreatedMs: ms(item.library),
            documentsCreatedMs: ms(item.documents))))
      XCTAssertEqual(store.current?.appleAdReports, item.isOpen ? .open : nil, "\(item)")
      XCTAssertEqual(try json()["apple_ad_reports"], item.isOpen ? .string("open") : nil, "\(item)")
      XCTAssertEqual(store.current?.isAppleAdsOwed, item.isOwed, "\(item)")
    }
  }

  func testOnlyTheFirstTryOfANewInstallOwesAToken() throws {
    let cases: [(executable: Int64?, library: Int64?, isNew: Bool)] = [
      (1_000 - 3 * Self.day, 1_000, true), (1_000 + Self.day, 1_000, true), (1_001 + Self.day, 1_000, false),
      (nil, 1_000, false), (1_000, nil, false),
    ]
    for (executable, library, isNew) in cases {
      disk[.install] = nil
      restart()
      let dates = InstallDates(executableCreatedMs: executable, libraryCreatedMs: library)
      XCTAssertEqual(try started(begin(dates)).isAppleAdsOwed, isNew)
      XCTAssertEqual(try json()["asa_owed"], isNew ? .bool(true) : nil)
    }
    disk[.install] = nil
    restart()
    XCTAssertFalse(try started(begin()).isAppleAdsOwed)
    // Not a later try, whatever the phone says then.
    store.failed(.other, nowMs: Self.start)
    XCTAssertFalse(try started(begin(Self.new)).isAppleAdsOwed)
    store.registered("i", isTokenOpen: true, nowMs: Self.start)
    XCTAssertNil(try json()["asa_owed"])
  }

  func testAFileThatCannotBeReadIsOfAnInstallFromBefore() throws {
    disk[.install] = "{"
    XCTAssertFalse(try started(begin(Self.new)).isAppleAdsOwed)
    disk.failReads(of: .install)
    restart()
    XCTAssertFalse(try started(begin(Self.new)).isAppleAdsOwed)
  }

  func testWhatIsOwedOutlivesTriesAndEndsWithTheToken() throws {
    let cases: [(hasToken: Bool, isOpen: Bool, isOwed: Bool)] = [
      (true, false, false), (false, true, true), (false, false, false),
    ]
    for (hasToken, isOpen, isOwed) in cases {
      disk[.install] = nil
      restart()
      _ = begin(Self.new)
      store.failed(.other, nowMs: Self.start)
      restart()
      XCTAssertTrue(try started(begin()).isAppleAdsOwed)
      store.registered("i", hasToken: hasToken, isTokenOpen: isOpen, nowMs: Self.start)
      restart()
      XCTAssertEqual(store.saved()?.isAppleAdsOwed, isOwed)
      XCTAssertEqual(store.saved()?.isAppleAdsClaimed, hasToken)
    }
  }

  func testWhatOtherSDKsKeepInTheFileStays() throws {
    let kept: JsonObject = [
      "referrer_claimed": .bool(true), "referrer_status": .string("organic"), "referrer_launches": .int(2),
      "referrer_sent": .bool(true), "asa_claimed": .bool(true), "asa_owed": .bool(true),
      "apple_ad_reports": .string("failed"), "apple_ad_reports_error": .string("SKANErrorDomain 10"),
      "recovered_from": .string("lost"),
    ]
    disk[.install] = SavedInstall.text("failed", agoMs: 0, kept)
    _ = begin()
    let json = try json()
    for (key, value) in kept.pairs { XCTAssertEqual(json[key], value, key) }
  }

  func testAnInstallThatTheServerLostStartsAgain() throws {
    let first = try started(begin(dates(1_000)))
    store.registered("lost", nowMs: Self.start)
    store.change {
      $0.isAppleAdsClaimed = true
      $0.isAppleAdsOwed = true
      $0.isReferrerSent = true
      $0.referrerLaunches = 3
      $0.appleAdReports = .called
      $0.appleAdReportsError = "SKANErrorDomain 10"
    }
    store.startAgain(insteadOf: "lost", nowMs: Self.start + 7)
    // Also when the app is closed before the try.
    for isNewProcess in [false, true] {
      if isNewProcess { restart() }
      let state = try XCTUnwrap(store.saved())
      XCTAssertEqual(state.status, .failed)
      XCTAssertEqual(state.attempt, 0)
      XCTAssertNotEqual(state.attemptID, first.attemptID)
      XCTAssertEqual(state.recoveredFrom, "lost")
      XCTAssertNil(state.installID)
      XCTAssertNil(state.lastError)
      XCTAssertEqual(state.createdAtMs, Self.start + 7)
      XCTAssertEqual(state.documentsCreatedMs, 1_000)
      XCTAssertTrue(state.isReferrerClaimed)
      XCTAssertEqual(state.referrerStatus, "not_android")
      XCTAssertFalse(state.isAppleAdsClaimed, "that was the token of the lost one")
      XCTAssertFalse(state.isAppleAdsOwed)
      XCTAssertEqual(state.appleAdReports, .called, "the app on the phone is the same")
      XCTAssertEqual(state.appleAdReportsError, "SKANErrorDomain 10")
      XCTAssertFalse(state.isReferrerSent)
      XCTAssertEqual(state.referrerLaunches, 0)
    }
    XCTAssertEqual(try started(begin(dates(1_000))).attempt, 1)
  }

  /// A new id for each try would count one install several times.
  func testWithADiskThatWritesNothingTheIdStaysTheSameInOneProcess() throws {
    disk.failWrites(of: .install)
    let first = try started(begin())
    store.failed(.other, nowMs: Self.start)
    let second = try started(begin())
    XCTAssertEqual(second.attemptID, first.attemptID)
    XCTAssertEqual(second.attempt, 2)
    store.registered("i", nowMs: Self.start)
    XCTAssertEqual(begin(), .tracked)
    XCTAssertNil(disk[.install])
  }

  func testAskingWhatIsSavedChangesNothing() {
    disk[.install] = SavedInstall.text("pending", agoMs: 0)
    XCTAssertEqual(store.saved()?.status, .pending)
    store.change { $0.installID = "x" }
    XCTAssertNil(store.current)
    XCTAssertEqual(disk.operations, [.read(.install)])
  }
}
