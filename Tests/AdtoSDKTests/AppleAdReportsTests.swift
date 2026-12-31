import XCTest

@testable import AdtoSDK

/// The one call that lets Apple's reports about ads begin: when it is made, that it is made
/// once, and what the server hears about it.
final class AppleAdReportsTests: XCTestCase {
  private static let settings = "/api/v1/sdk-config"
  private static let endpoint = "NSAdvertisingAttributionReportEndpoint"
  private static let hour: Int64 = 3_600_000
  private static let day: Int64 = 86_400_000
  /// The day of the install on the phone of the tests.
  private static let installed: Int64 = 1_798_000_000_000

  /// A new install of an app that asks for copies and has no other SDK for ads. The settings
  /// are there from before.
  private func harness(_ change: (inout FakeDevice.Values) -> Void = { _ in }) -> Harness {
    let h = Harness.withALink(nil)
    h.device.values.infoTexts = [Self.endpoint: "https://adto.app"]
    change(&h.device.values)
    return h
  }

  /// The same without any settings yet.
  private func withoutSettings(_ reply: FakeServer.Reply) -> Harness {
    let h = harness()
    h.disk[.serverSettings] = nil
    h.server.reply(to: Self.settings, reply)
    return h
  }

  private static func answer(_ fields: JsonObject = [:], delayMs: Int64 = 0) -> FakeServer.Reply {
    var json: JsonObject = ["app_id": .string("a")]
    for (key, value) in fields.pairs { json[key] = value }
    return .json(Json.object(json).text, delayMs: delayMs)
  }

  private static let named = config([.appleAdReports])
  private static func config(_ collect: Set<AdtoCollection>?) -> AdtoConfig {
    var config = Harness.config
    config.collect = collect
    return config
  }

  private func calls(_ h: Harness) -> Int { h.device.count(of: .adReports) }
  /// What each request that registers the install said.
  private func said(_ h: Harness) -> [String?] { h.server.installs.map { $0["apple_ad_reports"]?.string } }
  private func errors(_ h: Harness) -> [String?] { h.server.installs.map { $0["apple_ad_reports_error"]?.string } }

  private func check(
    _ h: Harness, calls count: Int, _ words: [String?], _ name: String = "", file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(calls(h), count, "calls: \(name)", file: file, line: line)
    XCTAssertEqual(said(h), words, name, file: file, line: line)
  }

  // MARK: - Once

  func testANewInstallCallsOnceAndNeverAgain() async {
    let h = harness()
    await h.open(Harness.config)
    check(h, calls: 1, ["registered"])
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("registered"))
    await h.becameActive()
    for config in [Harness.config, Self.named, Harness.config] {
      await h.relaunch()
      await h.open(config)
      check(h, calls: 1, [])
    }
  }

  func testNothingHappensBeforeAScreen() async {
    let h = harness()
    await h.start()
    XCTAssertEqual(calls(h), 0)
    await h.sceneActive()
    XCTAssertEqual(calls(h), 1)
  }

  func testItIsSavedBeforeTheCall() async {
    let h = harness()
    let hold = h.device.hold(.beforeAdReports)
    await h.open(Harness.config)
    XCTAssertEqual(calls(h), 0)
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("called"))
    hold.release()
    await h.settle()
    XCTAssertEqual(calls(h), 1)
  }

  /// Between the mark and the call, and during the call. In both the next launch can't know
  /// whether iOS has it, so it does not call and says nothing.
  func testAProcessThatEndsAfterTheMarkNeverCallsAgain() async {
    for read in [FakeDevice.Read.beforeAdReports, .adReports] {
      let h = harness()
      let hold = h.device.hold(read)
      _ = h.server.holdAnswers(to: FakeServer.installs)
      await h.open(Harness.config)
      let before = calls(h)
      await h.close()
      hold.release()
      await h.settle()
      XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("called"), "\(read)")
      let after = calls(h)
      XCTAssertEqual(before, read == .adReports ? 1 : 0)
      await h.relaunch()
      await h.advance(120_000)
      for config in [Harness.config, Self.named] {
        await h.open(config)
        XCTAssertEqual(calls(h), after, "\(read)")
        XCTAssertEqual(said(h).compactMap { $0 }, [], "\(read)")
        await h.relaunch()
      }
    }
  }

  func testAProcessThatEndsBeforeTheMarkCallsInTheNextLaunch() async {
    let h = withoutSettings(Self.answer(delayMs: 60_000))
    await h.open(Harness.config)
    await h.advance(2_500)
    check(h, calls: 0, [nil])
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("open"))
    await h.relaunch()
    h.server.reply(to: Self.settings, Self.answer())
    // An update of the app in between does not make the install an old one.
    h.device.values.installDates?.executableCreatedMs = 1_798_000_000_000 + 3 * Self.day
    await h.open(Harness.config)
    check(h, calls: 1, [])
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("registered"))
  }

  func testWithoutTheMarkOnTheDiskThereIsNoCall() async {
    let h = harness()
    h.disk.failWrites(of: .install)
    await h.open(Harness.config)
    check(h, calls: 0, [nil])
    h.disk.failWrites(of: .install, false)
    await h.relaunch()
    await h.open(Harness.config)
    XCTAssertEqual(calls(h), 1)
    await h.relaunch()
    await h.open(Harness.config)
    XCTAssertEqual(calls(h), 1)
  }

  /// The write that starts the try goes through, and only the mark does not.
  func testAMarkThatCantBeSavedLeavesItToTheNextLaunch() async {
    let h = harness()
    let dates = h.device.hold(.installDates)
    await h.open(Harness.config)
    let disk = h.disk
    let next = disk.operations.count + 1
    for number in next..<next + 6 {
      disk.after(operation: number) {
        if disk.operations.last == .write(.install) { disk.failWrites(of: .install) }
      }
    }
    dates.release()
    await h.settle()
    check(h, calls: 0, [nil])
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("open"))
    disk.failWrites(of: .install, false)
    await h.relaunch()
    await h.advance(120_000)
    await h.open(Harness.config)
    XCTAssertEqual(calls(h), 1)
  }

  /// The disk works again at once, and what is saved after that must not say that iOS was called.
  func testAMarkThatFailedOnceIsNotSavedLater() async {
    let h = harness()
    let dates = h.device.hold(.installDates)
    await h.open(Harness.config)
    let disk = h.disk
    let hasFailed = Locked(false)
    let next = disk.operations.count + 1
    for number in next..<next + 6 {
      disk.after(operation: number) {
        // The first write starts the try. Only the one after it fails.
        guard disk.operations.last == .write(.install), !hasFailed.withLock({ $0 }) else { return }
        hasFailed.withLock { $0 = true }
        disk.fail(operation: number + 1)
      }
    }
    dates.release()
    await h.settle()
    check(h, calls: 0, [nil])
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("open"))
    await h.relaunch()
    await h.open(Harness.config)
    XCTAssertEqual(calls(h), 1)
  }

  func testTheErrorOfIOSGoesWithTheInstall() async {
    let h = harness { $0.adReports = .failed("SKANErrorDomain 10") }
    h.server.reply(to: FakeServer.installs, .error(503, "x"), .error(503, "x"), Claims.answer())
    await h.open(Harness.config)
    await h.advance(5_000)
    check(h, calls: 1, ["failed", "failed"])
    XCTAssertEqual(errors(h), ["SKANErrorDomain 10", "SKANErrorDomain 10"])
    // The next launch still knows it.
    await h.relaunch()
    await h.advance(120_000)
    await h.open(Harness.config)
    check(h, calls: 1, ["failed"])
    XCTAssertEqual(errors(h), ["SKANErrorDomain 10"])
  }

  func testWithoutAnErrorTheInstallNamesNone() async {
    for answer in [AdReportsAnswer.registered, .tooOld] {
      let h = harness { $0.adReports = answer }
      await h.open(Harness.config)
      XCTAssertEqual(errors(h), [nil], "\(answer)")
    }
  }

  func testAPhoneBeforeIOS154HasAWordOfItsOwn() async {
    let h = harness { $0.adReports = .tooOld }
    await h.open(Harness.config)
    XCTAssertEqual(said(h), ["ios_too_old"])
    // Decided at the first launch, also when the phone gets a newer iOS.
    h.device.values.adReports = .registered
    let before = calls(h)
    await h.relaunch()
    await h.open(Harness.config)
    XCTAssertEqual(calls(h), before)
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("ios_too_old"))
  }

  func testAnErrorIsLoggedAndNotTriedAgain() async {
    let h = harness { $0.adReports = .failed("SKANErrorDomain 10") }
    var config = Harness.config
    config.debugLogging = true
    await h.open(config)
    check(h, calls: 1, ["failed"])
    XCTAssertEqual(h.log.debugLines.filter { $0.contains("SKANErrorDomain 10") }.count, 1)
    XCTAssertEqual(h.log.warnings, [])
    h.device.values.adReports = .registered
    await h.relaunch()
    await h.open(config)
    XCTAssertEqual(calls(h), 1)
  }

  // MARK: - The Info.plist

  func testEitherKeyIsEnough() async {
    for key in [Self.endpoint, "AttributionCopyEndpoint"] {
      let h = harness { $0.infoTexts = [key: "https://adto.app"] }
      await h.open(Harness.config)
      check(h, calls: 1, ["registered"], key)
    }
  }

  func testWithoutAKeyThereIsNoCallAlsoWhenALaterVersionHasIt() async {
    for texts in [[:], [Self.endpoint: ""], [Self.endpoint: " \n"], ["NSAdvertisingAttribution": "https://adto.app"]] {
      for config in [Harness.config, Self.named] {
        let h = harness { $0.infoTexts = texts }
        await h.open(config)
        check(h, calls: 0, ["no_endpoint"], "\(texts)")
        await h.relaunch()
        h.device.values.infoTexts = [Self.endpoint: "https://adto.app"]
        await h.open(config)
        XCTAssertEqual(calls(h), 0, "\(texts)")
      }
    }
  }

  // MARK: - A new install

  /// The same phones as in the tests of the Apple Ads token.
  func testAPhoneThatHadTheAppNeverCalls() async {
    func file(_ status: String) -> (Harness) -> Void {
      { $0.disk[.install] = SavedInstall.text(status, agoMs: Self.day) }
    }
    let phones: [(String, (Harness) -> Void)] = [
      ("a registration that failed", file("failed")), ("one that the end of the app cut short", file("pending")),
      ("one that an older version gave up", file("abandoned")),
      ("a damaged file", { $0.disk[.install] = #"{"v":2"# }),
      (
        "an update that brings the SDK",
        { $0.device.values.installDates?.executableCreatedMs = 1_798_000_000_000 + 2 * Self.day }
      ),
      (
        "an update on the day of the install",
        { $0.device.values.installDates?.executableCreatedMs = Self.installed + Self.hour + 1 }
      ),
      ("no date of a folder", { $0.device.values.installDates?.documentsCreatedMs = nil }),
      ("no install dates", { $0.device.values.installDates = nil }),
      ("no date of the build", { $0.device.values.installDates?.executableCreatedMs = nil }),
    ]
    for (name, arrange) in phones {
      for config in [Harness.config, Self.named] {
        let h = harness()
        arrange(h)
        await h.open(config)
        check(h, calls: 0, ["not_new"], name)
        await h.relaunch()
        await h.open(config)
        XCTAssertEqual(calls(h), 0, name)
      }
    }
  }

  /// A build that arrives while the app is being installed, or one that was made long before.
  func testABuildThatIsNotNewerThanTheInstallByMoreThanAnHourCalls() async {
    for executableMs in [Self.installed + Self.hour, Self.installed - 30 * Self.day] {
      let h = harness { $0.installDates?.executableCreatedMs = executableMs }
      await h.open(Harness.config)
      check(h, calls: 1, ["registered"], "\(executableMs)")
    }
  }

  /// Apple takes the first value for 60 days after the install.
  func testSixtyDaysAfterTheInstallThereIsNoFirstCall() async {
    for (isLate, word) in [(false, "registered"), (true, "too_late")] {
      for config in [Harness.config, Self.named] {
        let h = harness()
        let installedMs = h.time.wallMs() - 60 * Self.day + (isLate ? 0 : 1)
        h.device.values.installDates = InstallDates(
          executableCreatedMs: installedMs, libraryCreatedMs: installedMs, documentsCreatedMs: installedMs,
          firstInstallMs: installedMs, latestInstallMs: installedMs)
        await h.open(config)
        check(h, calls: isLate ? 0 : 1, [word])
      }
    }
  }

  func testAYesSixtyDaysAfterTheInstallIsTooLate() async throws {
    let h = harness()
    await h.open(enabled: false)
    await h.advance(58 * Self.day)
    try await h.adto.setEnabled(true)
    await h.settle()
    check(h, calls: 0, ["too_late"])
  }

  /// The settings never came, and now they do.
  func testAnOpenInstallIsOverAfterSixtyDays() async {
    let h = withoutSettings(.error(503, "x"))
    await h.open(Harness.config)
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("open"))
    await h.close()
    await h.advance(58 * Self.day)
    h.server.reply(to: Self.settings, Self.answer())
    await h.relaunch()
    await h.open(Harness.config)
    XCTAssertEqual(calls(h), 0)
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("too_late"))
  }

  func testAnUpdateOfARegisteredInstallNeverCalls() async {
    let h = harness()
    h.disk[.install] = SavedInstall.text("tracked", agoMs: Self.day, ["install_id": .string("ins 1")])
    for config in [Harness.config, Self.named] {
      await h.open(config)
      check(h, calls: 0, [])
      await h.relaunch()
    }
  }

  func testAReinstallIsNew() async {
    let h = harness { $0.installDates?.firstInstallMs = 1_798_000_000_000 - 90 * Self.day }
    await h.open(Harness.config)
    check(h, calls: 1, ["registered"])
  }

  func testAnInstallThatTheServerLostIsNotCalledForAgain() async {
    let h = harness()
    await h.open(Harness.config)
    h.server.forgetRequests()
    h.server.reply(to: FakeServer.installs, Claims.answer(id: "new"))
    await h.core { $0.slots.install.recover(Claims.id) }
    await h.settle()
    XCTAssertEqual(h.server.installs.map { $0["recovered_from"] }, [.string(Claims.id)])
    check(h, calls: 1, ["registered"])
  }

  /// The file says what the old phone did.
  func testABackupOnAnotherPhoneIsANewInstall() async {
    for word in ["registered", "called", "off"] {
      let h = harness()
      h.disk[.install] = SavedInstall.text(
        "tracked", agoMs: Self.day,
        ["package_first_install_ts": .int(5), "install_id": .string("old"), "apple_ad_reports": .string(word)])
      await h.open(Harness.config)
      check(h, calls: 1, ["registered"], word)
    }
  }

  /// Nobody can tell whether the file with the open question is of this phone.
  func testAFileThatCantBeComparedDoesNotCall() async {
    let h = harness { $0.installDates = nil }
    h.disk[.install] = SavedInstall.text(
      "tracked", agoMs: Self.day,
      [
        "package_first_install_ts": .int(Self.installed), "install_id": .string("old"),
        "apple_ad_reports": .string("open"),
      ])
    await h.open(Harness.config)
    XCTAssertEqual(calls(h), 0)
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("open"))
  }

  func testAWordOfALaterVersionSaysThatItIsDecided() async {
    let h = harness()
    h.disk[.install] = SavedInstall.text("failed", agoMs: Self.day, ["apple_ad_reports": .string("something")])
    await h.open(Harness.config)
    check(h, calls: 0, [nil])
  }

  // MARK: - Consent

  func testItWaitsForAYes() async throws {
    let h = harness()
    await h.open(enabled: false)
    await h.advance(60_000)
    check(h, calls: 0, [])
    XCTAssertNil(h.disk[.install])
    try await h.adto.setEnabled(true)
    await h.settle()
    check(h, calls: 1, ["registered"])
  }

  func testAfterANoItNeverCalls() async throws {
    let h = harness()
    await h.open(enabled: false)
    try await h.adto.setEnabled(false)
    await h.settle()
    XCTAssertEqual(calls(h), 0)
    for _ in 1...2 {
      await h.relaunch()
      await h.open()
      XCTAssertEqual(calls(h), 0)
    }
  }

  func testANoWhileTheSettingsAreOnTheirWayStopsIt() async throws {
    let h = withoutSettings(Self.answer())
    let answers = h.server.holdAnswers(to: Self.settings)
    await h.open(Harness.config)
    await h.advance(2_500)
    check(h, calls: 0, [nil])
    try await h.adto.setEnabled(false)
    answers.release()
    await h.settle()
    XCTAssertEqual(calls(h), 0)
    // Asked again, the user says yes.
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(calls(h), 1)
  }

  /// Nothing was called for it, and it is still a new install.
  func testAYesInALaterLaunchStillCallsOnce() async throws {
    for isRegistered in [true, false] {
      let h = withoutSettings(Self.answer(delayMs: 5_000))
      if !isRegistered { h.server.reply(to: FakeServer.installs, .error(503, "x")) }
      await h.open(Harness.config)
      await h.advance(4_000)
      try await h.adto.setEnabled(false)
      await h.relaunch()
      await h.open(Harness.config)
      await h.advance(120_000)
      XCTAssertEqual(calls(h), 0)
      XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("open"))
      try await h.adto.setEnabled(true)
      await h.advance(20_000)
      XCTAssertEqual(calls(h), 1)
      XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("registered"))
    }
  }

  /// The mark is there and iOS was not called. That is sure, so a yes can still do it.
  func testANoBetweenTheMarkAndTheCallStopsIt() async throws {
    let h = harness()
    let hold = h.device.hold(.beforeAdReports)
    await h.open(Harness.config)
    try await h.adto.setEnabled(false)
    hold.release()
    await h.settle()
    XCTAssertEqual(calls(h), 0)
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("open"))
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(calls(h), 1)
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(calls(h), 1)
  }

  /// A no and a yes, both while the call waits for its turn. There is one call, and not a
  /// second one for the yes.
  func testANoAndAYesBeforeTheCallMakeOneCall() async throws {
    let h = harness()
    let hold = h.device.hold(.beforeAdReports)
    await h.open(Harness.config)
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await h.settle()
    hold.release()
    await h.settle()
    XCTAssertEqual(calls(h), 1)
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("registered"))
  }

  func testANoDuringTheCallKeepsHowItEnded() async throws {
    let h = harness()
    let hold = h.device.hold(.adReports)
    await h.open(Harness.config)
    try await h.adto.setEnabled(false)
    hold.release()
    await h.settle()
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("registered"))
    XCTAssertEqual(calls(h), 1)
  }

  // MARK: - The app's list and the dashboard

  func testAListWithoutItNeverCallsWhateverTheDashboardSays() async {
    for list: Set<AdtoCollection> in [[], [.deviceTier, .pasteboard, .appleSearchAdsToken, .adId]] {
      for account in [true, false] {
        let h = harness()
        h.saveSettings(["apple_ad_reports": .bool(account)])
        await h.open(Self.config(list))
        check(h, calls: 0, ["off"], "\(list)")
        await h.relaunch()
        await h.open(Harness.config)
        XCTAssertEqual(calls(h), 0, "decided at the first launch")
      }
    }
  }

  func testAListWithItCalls() async {
    let h = harness()
    await h.open(Self.named)
    check(h, calls: 1, ["registered"])
  }

  func testTheDashboardCanTurnItOffAlsoWhenTheAppNamesIt() async {
    let cases: [(JsonObject, Bool)] = [
      ([:], true), (["apple_ad_reports": .null], true), (["apple_ad_reports": .bool(true)], true),
      (["apple_ad_reports": .bool(false)], false), (["apple_ads_token": .bool(false)], true),
    ]
    for (fields, isOn) in cases {
      for config in [Harness.config, Self.named] {
        for isSaved in [true, false] {
          let h = isSaved ? harness() : withoutSettings(Self.answer(fields))
          if isSaved { h.saveSettings(fields) }
          await h.open(config)
          check(h, calls: isOn ? 1 : 0, [isOn ? "registered" : "off"], "\(fields)")
          await h.relaunch()
          h.saveSettings()
          await h.open(config)
          XCTAssertEqual(calls(h), isOn ? 1 : 0, "decided at the first launch")
        }
      }
    }
  }

  // MARK: - The first answer about the settings

  func testLateSettingsDoNotHoldTheInstallAndTheCallWaitsForThem() async {
    for config in [Harness.config, Self.named] {
      for isOn in [true, false] {
        let h = withoutSettings(Self.answer(["apple_ad_reports": .bool(isOn)], delayMs: 10_000))
        await h.open(config)
        await h.advance(2_499)
        check(h, calls: 0, [])
        await h.advance(1)
        check(h, calls: 0, [nil])
        await h.advance(10_000)
        check(h, calls: isOn ? 1 : 0, [nil])
        XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string(isOn ? "registered" : "off"))
        XCTAssertEqual(h.server.requests(to: Self.settings).count, 1)
      }
    }
  }

  /// The dashboard may have changed since they were saved.
  func testSettingsThatAreNoLongerFreshAreNoAnswer() async {
    for config in [Harness.config, Self.named] {
      for (saved, isOn) in [(true, false), (false, true), (true, true)] {
        let h = harness()
        h.saveSettings(["apple_ad_reports": .bool(saved)])
        await h.advance(Self.hour)
        h.server.reply(to: Self.settings, Self.answer(["apple_ad_reports": .bool(isOn)], delayMs: 10_000))
        await h.open(config)
        check(h, calls: 0, [nil], "saved \(saved), now \(isOn)")
        await h.advance(10_000)
        check(h, calls: isOn ? 1 : 0, [nil], "saved \(saved), now \(isOn)")
        XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string(isOn ? "registered" : "off"))
      }
    }
  }

  func testAYesDaysLaterWaitsForTheSettingsOfToday() async throws {
    let h = harness()
    await h.open(enabled: false)
    await h.advance(3 * Self.day)
    h.server.reply(to: Self.settings, Self.answer(["apple_ad_reports": .bool(false)], delayMs: 5_000))
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(calls(h), 0)
    await h.advance(5_000)
    XCTAssertEqual(calls(h), 0)
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("off"))
  }

  /// The server may say that they are only good for this moment.
  func testSettingsThatAreNotKeptCountWhenTheyCome() async {
    for delayMs: Int64 in [0, 10_000] {
      let h = withoutSettings(Self.answer(["cache_seconds": .int(0)], delayMs: delayMs))
      await h.open(Harness.config)
      await h.advance(20_000)
      XCTAssertEqual(calls(h), 1, "\(delayMs)")
    }
  }

  func testWithoutAnAnswerThereIsNoCallUntilALaunchThatGetsOne() async {
    let h = withoutSettings(.error(503, "x"))
    await h.open(Harness.config)
    check(h, calls: 0, [nil])
    await h.relaunch()
    await h.open(Harness.config)
    XCTAssertEqual(calls(h), 0)
    h.server.reply(to: Self.settings, Self.answer())
    await h.relaunch()
    await h.open(Harness.config)
    check(h, calls: 1, [])
  }

  /// Without a connection at the start nobody asks for the settings again in this launch, but
  /// once the install is registered there is one.
  func testAConnectionThatComesBackBringsTheSettings() async {
    let h = withoutSettings(.fails(.connection))
    h.server.reply(to: FakeServer.installs, .fails(.connection), .fails(.connection), Claims.answer())
    await h.open(Harness.config)
    await h.advance(5_000)
    XCTAssertEqual(h.server.installs.count, 2)
    h.server.reply(to: Self.settings, Self.answer())
    await h.advance(40_000)
    XCTAssertEqual(h.server.installs.count, 3)
    XCTAssertEqual(calls(h), 1)
    XCTAssertEqual(h.server.requests(to: Self.settings).count, 2)
  }

  /// The same when there are old ones.
  func testAConnectionThatComesBackReplacesOldSettings() async {
    let h = harness()
    await h.advance(Self.hour)
    h.server.reply(to: Self.settings, .fails(.connection))
    h.server.reply(to: FakeServer.installs, .fails(.connection), .fails(.connection), Claims.answer())
    await h.open(Harness.config)
    await h.advance(5_000)
    XCTAssertEqual(calls(h), 0)
    h.server.reply(to: Self.settings, Self.answer())
    await h.advance(40_000)
    XCTAssertEqual(calls(h), 1)
    XCTAssertEqual(h.server.requests(to: Self.settings).count, 2)
  }

  /// The settings are only asked for again when something waits for them.
  func testARegisteredInstallDoesNotAskForTheSettingsAgainWithoutAReason() async {
    let h = withoutSettings(.error(503, "x"))
    h.device.values.infoTexts = [:]
    await h.open(Harness.config)
    check(h, calls: 0, ["no_endpoint"])
    XCTAssertEqual(h.server.requests(to: Self.settings).count, 1)
  }

  // MARK: - How long the install waits

  func testACallThatTakesLongHoldsTheInstallForHalfASecond() async {
    let h = harness()
    let hold = h.device.hold(.adReports)
    h.server.reply(to: FakeServer.installs, .error(503, "x"), .error(503, "x"), Claims.answer())
    await h.open(Harness.config)
    await h.advance(499)
    check(h, calls: 1, [])
    await h.advance(1)
    check(h, calls: 1, [nil])
    hold.release()
    await h.advance(40_000)
    check(h, calls: 1, [nil, "registered", "registered"])
  }

  func testTheInstallGoesOutAsSoonAsTheCallHasEnded() async {
    let h = harness()
    let hold = h.device.hold(.adReports)
    await h.open(Harness.config)
    await h.advance(100)
    check(h, calls: 1, [])
    hold.release()
    await h.settle()
    check(h, calls: 1, ["registered"])
  }

  func testANoEndsTheWaitForTheCall() async throws {
    let h = harness()
    _ = h.device.hold(.adReports)
    await h.open(Harness.config)
    try await h.adto.setEnabled(false)
    await h.settle()
    XCTAssertEqual(h.savedInstall?["last_error"], .string("interrupted"))
    XCTAssertEqual(h.server.installs.count, 0)
  }

  // MARK: - Other SDKs

  private static let others: [(classes: [String], word: String, offSwitch: String?)] =
    [
      (["ADJSKAdNetwork"], "left_to_adjust", nil), (["ADJConfig"], "left_to_adjust", nil),
      (["AppsFlyerLib"], "left_to_appsflyer", nil), (["AFSDKLessClient"], "left_to_appsflyer", nil),
      (["Singular"], "left_to_singular", nil), (["BNCSKAdNetwork"], "left_to_branch", nil),
      (["KVAMeasurement"], "left_to_kochava", nil), (["KVATracker"], "left_to_kochava", nil),
      (["TenjinSDK"], "left_to_tenjin", nil),
      (["FIRAnalytics"], "left_to_firebase", "GOOGLE_ANALYTICS_REGISTRATION_WITH_AD_NETWORK_ENABLED"),
      (["APMAnalytics"], "left_to_firebase", "GOOGLE_ANALYTICS_REGISTRATION_WITH_AD_NETWORK_ENABLED"),
      (["FBSDKAppEvents"], "left_to_meta", "FacebookSKAdNetworkReportEnabled"),
      (["TikTokBusiness"], "left_to_tiktok", nil),
    ] + small.map { ([$0], "left_to_other", nil) }

  private static let small = [
    "Airbridge.Airbridge", "AirBridge", "AMASKAdNetworkRequestor", "YMMSKAdNetworkRequestor", "AffiseStoreKitWrapper",
    "JustTrackSDK.JustTrackSdkImpl", "SESKAdNetwork", "ADTSKAdNetwork", "SAAKAppAdsKit", "LinkrunnerKit.LinkrunnerSDK",
    "LinkrunnerRNBridge", "FPAnalytics", "RNSKAdNetwork", "SKAdNetworkModule",
    "ExpoSkadnetworkModule.ExpoSkadnetworkModule",
  ]

  func testEveryNameInTheListIsTested() {
    XCTAssertEqual(Set(OtherAdSDK.all.flatMap(\.classes)), Set(Self.others.flatMap(\.classes)))
  }

  func testNextToAnotherSDKItStaysSilentAlsoWhenThatIsGoneLater() async {
    for (classes, word, _) in Self.others {
      let h = harness { $0.classes = Set(classes) }
      await h.open(Harness.config)
      check(h, calls: 0, [word], word)
      await h.relaunch()
      h.device.values.classes = []
      await h.open(Harness.config)
      XCTAssertEqual(calls(h), 0, word)
    }
  }

  func testAnotherSDKNeedsNoSettingsToBeNamed() async {
    let h = withoutSettings(.error(503, "x"))
    h.device.values.classes = ["ADJSKAdNetwork"]
    await h.open(Harness.config)
    check(h, calls: 0, ["left_to_adjust"])
  }

  func testAnSDKThatIsTurnedOffInTheInfoPlistDoesNotCount() async {
    for (classes, word, offSwitch) in Self.others {
      for value in [true, false] {
        guard let offSwitch else { continue }
        let h = harness {
          $0.classes = Set(classes)
          $0.infoSwitches = [offSwitch: value]
        }
        await h.open(Harness.config)
        check(h, calls: value ? 0 : 1, [value ? word : "registered"], "\(word) \(value)")
      }
    }
  }

  /// Meta's SDK looks for its switch in the UserDefaults first, and saves it there when the app
  /// sets it in code.
  func testMetaCountsAsOffOnlyWhenNothingSaysOn() async {
    let key = "FacebookSKAdNetworkReportEnabled"
    let cases: [(plist: Bool?, saved: Bool?, isOff: Bool)] = [
      (false, nil, true), (false, false, true), (false, true, false), (nil, true, false), (nil, false, false),
      (true, false, false), (nil, nil, false),
    ]
    for (plist, saved, isOff) in cases {
      let h = harness {
        $0.classes = ["FBSDKAppEvents"]
        $0.infoSwitches[key] = plist
        $0.savedSwitches[key] = saved
      }
      await h.open(Harness.config)
      check(
        h, calls: isOff ? 1 : 0, [isOff ? "registered" : "left_to_meta"],
        "Info.plist \(String(describing: plist)), saved \(String(describing: saved))")
    }
  }

  /// Google's SDK reads its switch from the Info.plist alone.
  func testATrueInTheUserDefaultsSaysNothingAboutGoogle() async {
    let key = "GOOGLE_ANALYTICS_REGISTRATION_WITH_AD_NETWORK_ENABLED"
    let h = harness {
      $0.classes = ["FIRAnalytics"]
      $0.infoSwitches[key] = false
      $0.savedSwitches[key] = true
    }
    await h.open(Harness.config)
    check(h, calls: 1, ["registered"])
  }

  /// Those that are sure to register come first in the list.
  func testOfTwoOtherSDKsTheFirstInTheListIsNamed() async {
    let h = harness { $0.classes = ["FPAnalytics", "ADJConfig"] }
    await h.open(Harness.config)
    check(h, calls: 0, ["left_to_adjust"])
  }

  func testAnotherSDKAddedByAnUpdateStopsALaterCall() async {
    let h = withoutSettings(.error(503, "x"))
    await h.open(Harness.config)
    await h.relaunch()
    h.server.reply(to: Self.settings, Self.answer())
    h.device.values.classes = ["ADJConfig"]
    await h.open(Harness.config)
    XCTAssertEqual(calls(h), 0)
    XCTAssertEqual(h.savedInstall?["apple_ad_reports"], .string("left_to_adjust"))
  }

  func testOneThatIsTurnedOffDoesNotHideAnother() async {
    let h = harness {
      $0.classes = ["FBSDKAppEvents", "FIRAnalytics", "TikTokBusiness"]
      $0.infoSwitches = [
        "FacebookSKAdNetworkReportEnabled": false, "GOOGLE_ANALYTICS_REGISTRATION_WITH_AD_NETWORK_ENABLED": false,
      ]
    }
    await h.open(Harness.config)
    check(h, calls: 0, ["left_to_tiktok"])
  }

  func testTheSwitchOfOneSDKSaysNothingAboutAnother() async {
    let h = harness {
      $0.classes = ["ADJSKAdNetwork"]
      $0.infoSwitches = ["FacebookSKAdNetworkReportEnabled": false]
    }
    await h.open(Harness.config)
    check(h, calls: 0, ["left_to_adjust"])
  }

  func testNamingItInTheListGoesBeforeEveryOtherSDK() async {
    for (classes, word, _) in Self.others {
      let h = harness { $0.classes = Set(classes) }
      await h.open(Self.named)
      check(h, calls: 1, ["registered"], word)
    }
  }

  /// Apple wants a reason for each app that has the call in it.
  func testThePrivacyManifestSaysWhyTheUserDefaultsAreRead() throws {
    var root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
    for _ in 0..<3 { root.deleteLastPathComponent() }
    let data = try Data(contentsOf: root.appendingPathComponent("Sources/AdtoSDK/PrivacyInfo.xcprivacy"))
    let manifest = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
    let read = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
    XCTAssertEqual(
      read.map { $0["NSPrivacyAccessedAPIType"] as? String }, ["NSPrivacyAccessedAPICategoryUserDefaults"])
    XCTAssertEqual(read.map { $0["NSPrivacyAccessedAPITypeReasons"] as? [String] }, [["CA92.1"]])
  }

  // MARK: - The words

  func testTheWordsAreSavedAndReadBack() {
    let states = AppleAdReports.Outcome.allCases.map(AppleAdReports.State.done) + [.open, .called]
    for state in states { XCTAssertEqual(AppleAdReports.State(saved: state.text), state) }
    XCTAssertEqual(Set(states.map(\.text)).count, states.count)
  }
}
