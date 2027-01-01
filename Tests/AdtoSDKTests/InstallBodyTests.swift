import XCTest

@testable import AdtoSDK

/// What the request that registers the install says about the phone.
final class InstallBodyTests: XCTestCase {
  /// The body of the first request, without the id, which is made up anew.
  private func body(
    _ h: Harness = Harness(), _ config: AdtoConfig = Harness.config, file: StaticString = #filePath, line: UInt = #line
  ) async throws -> JsonObject {
    await h.start(config)
    await h.sceneActive()
    XCTAssertEqual(h.server.installs.count, 1, file: file, line: line)
    var body = try XCTUnwrap(h.server.installs.first, file: file, line: line)
    XCTAssertNotNil(body["install_attempt_id"]?.string, file: file, line: line)
    body["install_attempt_id"] = nil
    return body
  }

  private func body(_ change: (inout FakeDevice.Values) -> Void) async throws -> JsonObject {
    let h = Harness()
    change(&h.device.values)
    return try await body(h)
  }

  private static let withoutDeviceTier: AdtoConfig = {
    var config = Harness.config
    config.collect = []
    return config
  }()

  private static let deviceTier: [String: Json] = [
    "device_id": .string("0A1B2C3D-0000-4000-8000-000000000001"), "device_model": .string("iPhone16,1"),
    "device_manufacturer": .string("Apple"), "device_kind": .string("phone"), "cpu_type": .string("arm64"),
    "screen_width": .string("1179"), "screen_height": .string("2556"), "screen_density": .string("3.000"),
    "connectivity_type": .string("wifi"), "text_size": .int(17), "dark_mode": .bool(false),
    "high_contrast": .bool(false), "reduce_motion": .bool(false), "is_physical_device": .bool(true),
  ]
  /// What needs no answer from the phone.
  private static let always: [String: Json] = [
    "app_platform": .string("ios_native"), "os": .string("ios"), "timezone": .string("2:00:00.000000"),
    "utc_offset_min": .int(120),
    "metadata": Json(
      #"{"sdk_version":"\#(SDKVersion.current)","platform":"ios","is_mobile":true,"api_version":"v1","#
        + #""logged_via":"ios_native_sdk_auto","timestamp":"2026-12-25T12:00:00.000Z"}"#)!,
    "attempt": .int(1), "created_at_client": .string("2026-12-25T12:00:00.000Z"),
    "sent_at_client": .string("2026-12-25T12:00:00.000Z"), "referrer_status": .string("not_android"),
    "referrer_attempts": .int(0), "referrer_wait_ms": .int(0), "apple_ad_reports": .string("no_endpoint"),
    "apple_ad_reports_endpoint": .string("none"),
  ]
  private static let app: [String: Json] = [
    "app_version": .string("1.0.0"), "app_build_number": .string("1"), "package_name": .string("app.adto.harness"),
    "installer_package": .string("com.apple"), "install_time": .int(1_798_000_000_000),
    "update_time": .int(1_798_000_000_000),
  ]
  private static let rest: [String: Json] = [
    "os_version": .string("17.5.1"), "language": .string("en_US"), "install_state": .string("install"),
    "first_install_ts": .int(1_798_000_000_000),
  ]
  private static func all(_ parts: [String: Json]...) -> [String: Json] {
    parts.reduce(into: [:]) { $0.merge($1) { one, _ in one } }
  }

  /// Every key and every value, and nothing else.
  private func check(
    _ body: JsonObject, _ expected: [String: Json], _ name: String = "", file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let sent = Dictionary(uniqueKeysWithValues: body.pairs.map { ($0.key, $0.value) })
    for key in Set(sent.keys).union(expected.keys).sorted() where sent[key] != expected[key] {
      XCTFail(
        "\(name) \(key): sent \(sent[key]?.text ?? "nothing"), expected \(expected[key]?.text ?? "nothing")",
        file: file, line: line)
    }
  }

  func testEverythingThatAPhoneTells() async throws {
    check(try await body(), Self.all(Self.always, Self.deviceTier, Self.app, Self.rest))
  }

  func testWithoutTheDeviceTierNothingOfItIsReadOrSent() async throws {
    let h = Harness()
    check(try await body(h, Self.withoutDeviceTier), Self.all(Self.always, Self.app, Self.rest))
    let reads = Set(h.device.reads)
    XCTAssertEqual(reads, [.appInfo, .installDates, .osVersion])
    XCTAssertEqual(h.server.pings.count, 0)
  }

  func testAPhoneThatTellsNothing() async throws {
    for config in [Harness.config, Self.withoutDeviceTier] {
      let h = Harness()
      h.device.values.appInfo = nil
      h.device.values.installDates = nil
      h.device.values.vendorID = nil
      h.device.values.connectionType = nil
      h.device.values.language = nil
      h.device.values.osVersion = nil
      h.device.values.hardware = nil
      h.device.values.screen = nil
      h.device.values.displaySettings = nil
      check(try await body(h, config), Self.always)
      XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    }
  }

  func testAnAppInfoWithNothingInIt() async throws {
    check(try await body { $0.appInfo = AppInfo() }, Self.all(Self.always, Self.deviceTier, Self.rest))
    check(
      try await body { $0.hardware?.model = nil },
      Self.all(Self.always, Self.deviceTier, Self.app, Self.rest).filter { $0.key != "device_model" })
  }

  /// One value of the phone at a time, and only its own field may change.
  func testEachFieldComesFromItsOwnValue() async throws {
    let day: Int64 = 86_400_000
    let at: Int64 = 1_700_000_000_000
    let cases: [(String, Json, @Sendable (inout FakeDevice.Values) -> Void)] = [
      ("app_version", .string("2.4.0"), { $0.appInfo?.version = "2.4.0" }),
      ("app_build_number", .string("118"), { $0.appInfo?.buildNumber = "118" }),
      ("package_name", .string("com.example.shop"), { $0.appInfo?.bundleID = "com.example.shop" }),
      ("installer_package", .string("com.apple.testflight"), { $0.appInfo?.installer = "com.apple.testflight" }),
      ("install_time", .int(at), { $0.appInfo?.installedMs = at }),
      ("update_time", .int(at), { $0.appInfo?.updatedMs = at }),
      ("os_version", .string("18.0"), { $0.osVersion = "18.0" }),
      ("language", .string("zh_Hans_CN"), { $0.language = "zh_Hans_CN" }),
      ("device_id", .string("other"), { $0.vendorID = "other" }),
      ("device_model", .string("iPad14,1"), { $0.hardware?.model = "iPad14,1" }),
      ("device_manufacturer", .string("Other"), { $0.hardware?.manufacturer = "Other" }),
      ("device_kind", .string("tablet"), { $0.hardware?.kind = .tablet }),
      ("cpu_type", .string("x86_64"), { $0.hardware?.cpu = "x86_64" }),
      ("is_physical_device", .bool(false), { $0.hardware?.isPhysical = false }),
      ("screen_width", .string("750"), { $0.screen?.widthPx = 750 }),
      ("screen_height", .string("1334"), { $0.screen?.heightPx = 1334 }),
      ("screen_density", .string("2.625"), { $0.screen?.density = 2.625 }),
      ("connectivity_type", .string("cellular"), { $0.connectionType = .cellular }),
      ("text_size", .int(19), { $0.displaySettings?.textSize = 19 }),
      ("dark_mode", .bool(true), { $0.displaySettings?.isDark = true }),
      ("high_contrast", .bool(true), { $0.displaySettings?.isHighContrast = true }),
      ("reduce_motion", .bool(true), { $0.displaySettings?.reducesMotion = true }),
      ("install_state", .string("update"), { $0.installDates?.executableCreatedMs! += 2 * day }),
      ("install_state", .string("reinstall"), { $0.installDates?.documentsCreatedMs! += 2 * day }),
      ("first_install_ts", .int(at), { $0.installDates = InstallDates(documentsCreatedMs: at) }),
      ("first_install_ts", .int(1_798_000_000_001), { $0.installDates?.firstInstallMs = 1_798_000_000_001 }),
    ]
    for (key, value, change) in cases {
      var expected = Self.all(Self.always, Self.deviceTier, Self.app, Self.rest)
      expected[key] = value
      check(try await body(change), expected, key)
    }
  }

  func testWithoutTheDatesOfThePhoneTheAppsOwnIsTheFirstInstall() async throws {
    var expected = Self.all(Self.always, Self.deviceTier, Self.app, Self.rest)
    expected["install_state"] = nil
    expected["first_install_ts"] = .int(7)
    expected["install_time"] = .int(7)
    let sent = try await body {
      $0.installDates = nil
      $0.appInfo?.installedMs = 7
    }
    check(sent, expected)
  }

  func testTheTimeZoneIsWrittenAsTheOtherSDKsDo() {
    for (offset, text) in [
      (0, "0:00:00.000000"), (180, "3:00:00.000000"), (-270, "-4:30:00.000000"), (-30, "-0:30:00.000000"),
      (345, "5:45:00.000000"), (840, "14:00:00.000000"), (-65, "-1:05:00.000000"),
    ] {
      XCTAssertEqual(InstallBody.timezone(offsetMin: offset), text)
    }
  }

  /// A read that never ends takes away its own fields only, and the install goes
  /// out all the same.
  func testAReadThatNeverEndsTakesOnlyItsOwnFields() async throws {
    let everything = Self.all(Self.always, Self.deviceTier, Self.app, Self.rest)
    let hardware = ["device_model", "device_manufacturer", "device_kind", "cpu_type", "is_physical_device"]
    let cases: [(FakeDevice.Read, Int64, [String])] = [
      (.installDates, 1_500, ["install_state"]), (.appInfo, 3_000, Array(Self.app.keys)),
      (.osVersion, 1_500, ["os_version"]), (.deviceID, 1_500, ["device_id"]), (.hardware, 1_500, hardware),
      (.screen, 1_500, ["screen_width", "screen_height", "screen_density"]),
      (.connectionType, 1_500, ["connectivity_type"]),
      (.displaySettings, 1_500, ["text_size", "dark_mode", "high_contrast", "reduce_motion"]),
    ]
    for (read, limitMs, keys) in cases {
      let h = Harness()
      h.saveSettings()
      let hold = h.device.hold(read)
      await h.open()
      await h.advance(limitMs - 1)
      XCTAssertEqual(h.server.installs.count, 0, "\(read)")
      await h.advance(1)
      XCTAssertEqual(h.server.installs.count, 1, "\(read)")
      var sent = try XCTUnwrap(h.server.installs.first)
      sent["install_attempt_id"] = nil
      var expected = everything
      for key in keys { expected[key] = nil }
      let now = Json.string(IsoTime.text(ms: h.time.wallMs()))
      expected["sent_at_client"] = now
      if read == .installDates { expected["created_at_client"] = now }
      sent["metadata"] = expected["metadata"]
      check(sent, expected, "\(read)")
      hold.release()
      await h.settle()
      XCTAssertEqual(h.server.installs.count, 1)
    }
  }

  func testAllReadsRunAtTheSameTime() async throws {
    let h = Harness()
    h.saveSettings()
    let reads: [FakeDevice.Read] = [
      .appInfo, .osVersion, .deviceID, .hardware, .screen, .connectionType, .displaySettings,
    ]
    for read in reads { _ = h.device.hold(read) }
    await h.open()
    XCTAssertEqual(Set(h.device.reads), Set(reads).union([.installDates, .pasteboardHasLink, .appleAdsToken]))
    await h.advance(3_000)
    XCTAssertEqual(h.server.installs.count, 1)
  }

  func testTheSignalsOfTheTapAreSent() async throws {
    let claims = FakeClaims()
    claims.signals = InstallSignals(pasteboardLink: "https://demo.adto.app/a?adto_click=b", appleAdsToken: "token")
    var expected = Self.all(Self.always, Self.deviceTier, Self.app, Self.rest)
    expected["clipboard_url"] = .string("https://demo.adto.app/a?adto_click=b")
    expected["asa_token"] = .string("token")
    check(try await body(Harness(wiring: claims.wiring)), expected)
    XCTAssertEqual(claims.entries, ["signals", "registered"])
  }

  func testASecondRequestSaysWhenItIsSent() async throws {
    let h = Harness()
    h.server.reply(to: FakeServer.installs, .error(503, "down"), .wire("install-verdict-organic"))
    await h.open()
    await h.advance(1_000)
    let sent = h.server.installs
    guard sent.count == 2 else { return XCTFail("\(sent.count) requests") }
    let sentAt = h.server.requests(to: FakeServer.installs)[1].sentAtMs
    XCTAssertGreaterThan(sentAt, 1_798_200_000_000)
    XCTAssertEqual(sent[1]["sent_at_client"], .string(IsoTime.text(ms: sentAt)))
    XCTAssertEqual(sent[1]["created_at_client"], sent[0]["created_at_client"])
    XCTAssertEqual(sent[1]["install_attempt_id"], sent[0]["install_attempt_id"])
    XCTAssertEqual(sent[1]["attempt"], .int(1), "it is the same try")
    XCTAssertNil(sent[1]["previous_error"])
  }

  func testTheRequestNamesTheVersionOfTheSDK() async throws {
    let h = Harness()
    await h.open()
    let request = try XCTUnwrap(h.server.requests(to: FakeServer.installs).first)
    XCTAssertEqual(request.headers["x-adto-sdk"], "adto-ios/\(SDKVersion.current)")
    XCTAssertEqual(request.method, "POST")
    XCTAssertNotNil(request.headers["x-adto-signature"])
  }
}
