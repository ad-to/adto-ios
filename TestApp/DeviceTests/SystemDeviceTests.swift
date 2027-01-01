import Security
import UIKit
import XCTest

@testable import AdtoSDK
@testable import AdtoShared
@testable import TestApp

/// The real device layer, in an app on the simulator.
final class SystemDeviceTests: XCTestCase {
  private let device = SystemDevice()

  override func setUp() {
    Keychain.empty()
  }

  override func tearDown() {
    Keychain.empty()
  }

  // MARK: - Device id

  @MainActor
  func testThePlainDeviceIDIsTheVendorIDAndIsNotStored() async throws {
    let expected = try XCTUnwrap(UIDevice.current.identifierForVendor?.uuidString)
    let id = await device.deviceID(persisted: false)
    XCTAssertEqual(id, expected)
    XCTAssertNil(Keychain.value("device_id"))
  }

  @MainActor
  func testThePersistedDeviceIDIsStoredWhereTheOtherSDKsLook() async throws {
    let expected = try XCTUnwrap(UIDevice.current.identifierForVendor?.uuidString)
    let id = await device.deviceID(persisted: true)
    XCTAssertEqual(id, expected)
    XCTAssertEqual(Keychain.value("device_id"), expected)
    // This phone only, so a backup never takes it to another one.
    XCTAssertEqual(
      Keychain.accessibility("device_id"), kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
  }

  func testADeviceIDStoredByAnotherSDKIsKept() async {
    Keychain.add("OLD-ID", account: "device_id")
    let id = await device.deviceID(persisted: true)
    XCTAssertEqual(id, "OLD-ID")
    XCTAssertEqual(AdtoDevice.deviceId(persist: true), "OLD-ID")
  }

  /// `DeviceID` repeats a rule of the shared files. This fails when the two
  /// stop agreeing on the entry.
  func testTheSharedFilesUseTheSameEntry() async {
    let shared = AdtoDevice.deviceId(persist: true)
    XCTAssertNotNil(shared)
    XCTAssertEqual(Keychain.value(DeviceID.account), shared)
    XCTAssertEqual(SharedReads.keychainService, "app.adto.sdk")
    let id = await device.deviceID(persisted: true)
    XCTAssertEqual(id, shared)
  }

  // MARK: - Install dates and app

  func testInstallDates() async throws {
    let read = await device.installDates()
    let dates = try XCTUnwrap(read)
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    for date in [
      dates.executableCreatedMs, dates.libraryCreatedMs, dates.documentsCreatedMs, dates.firstInstallMs,
      dates.latestInstallMs,
    ] {
      let date = try XCTUnwrap(date)
      XCTAssertGreaterThan(date, 1_700_000_000_000)
      XCTAssertLessThanOrEqual(date, now)
    }
    XCTAssertEqual(Keychain.value("first_install_time"), dates.firstInstallMs.map(String.init))
    XCTAssertEqual(Keychain.value("latest_install_time"), dates.latestInstallMs.map(String.init))
  }

  func testAFirstInstallDateStoredByAnotherSDKIsKept() async {
    Keychain.add("1760000000000", account: "first_install_time")
    let dates = await device.installDates()
    XCTAssertEqual(dates?.firstInstallMs, 1_760_000_000_000)
    XCTAssertEqual(Keychain.value("first_install_time"), "1760000000000")
  }

  func testAppInfo() async throws {
    let read = await device.appInfo()
    let info = try XCTUnwrap(read)
    XCTAssertEqual(info.bundleID, "app.adto.sdk.testapp")
    XCTAssertEqual(info.name, "TestApp")
    XCTAssertEqual(info.version, "1.0")
    XCTAssertEqual(info.buildNumber, "1")
    XCTAssertEqual(info.installer, "com.apple.simulator")
    XCTAssertNotNil(info.installedMs)
    XCTAssertNotNil(info.updatedMs)
    XCTAssertEqual(device.urlSchemes(), ["adto-testapp"])
  }

  // MARK: - Launch

  /// `UIApplication.shared` is nil there, although UIKit says it never is.
  @MainActor
  func testLaunchInfoBeforeUIKitHasStarted() {
    XCTAssertEqual(
      TestApp.launchInfoInInit, LaunchInfo(appState: nil, isPrewarmed: false, isProtectedDataAvailable: nil))
  }

  @MainActor
  func testLaunchInfoInARunningApp() {
    let info = device.launchInfo()
    XCTAssertTrue(info.appState == .active || info.appState == .inactive, "\(info)")
    XCTAssertEqual(info.isProtectedDataAvailable, true)
  }

  // MARK: - Pasteboard

  func testPasteboard() async {
    let link = "https://demo.adto.app/spring?adto_click=abcdefgh1234"
    UIPasteboard.general.url = URL(string: link)
    let hasLink = await device.pasteboardHasLink()
    XCTAssertEqual(hasLink, true)
    let count = await device.pasteboardChangeCount()
    let read = await device.readPasteboardLink()
    XCTAssertEqual(read, link)
    let countAfterReading = await device.pasteboardChangeCount()
    XCTAssertEqual(countAfterReading, count)

    let cleared = await device.clearPasteboard()
    XCTAssertTrue(cleared)
    let hasLinkAfterClearing = await device.pasteboardHasLink()
    XCTAssertEqual(hasLinkAfterClearing, false)
    let nothing = await device.readPasteboardLink()
    XCTAssertNil(nothing)
  }

  func testAPasteboardWithoutALinkIsNotRead() async {
    UIPasteboard.general.string = "just a note"
    let hasLink = await device.pasteboardHasLink()
    XCTAssertEqual(hasLink, false)
    let read = await device.readPasteboardLink()
    XCTAssertNil(read)
  }

  // MARK: - The phone

  func testLanguage() throws {
    let tag = try XCTUnwrap(Locale.preferredLanguages.first)
    XCTAssertEqual(device.language(), PhoneLanguage.text(tag))
    XCTAssertNotNil(device.language())
  }

  @MainActor
  func testPhone() async throws {
    let version = await device.osVersion()
    XCTAssertEqual(version, UIDevice.current.systemVersion)
    let read = await device.hardware()
    let hardware = try XCTUnwrap(read)
    XCTAssertEqual(hardware.manufacturer, "Apple")
    XCTAssertEqual(hardware.isPhysical, false)
    let model = try XCTUnwrap(hardware.model)
    XCTAssertTrue(model.hasPrefix("iPhone") || model.hasPrefix("iPad"), "\(model) is not the model of an iPhone")
    XCTAssertEqual(hardware.kind, model.hasPrefix("iPad") ? .tablet : .phone)
  }

  @MainActor
  func testScreenAndDisplaySettings() async throws {
    let read = await device.screen()
    let screen = try XCTUnwrap(read)
    XCTAssertEqual(screen.density, Double(UIScreen.main.scale))
    XCTAssertEqual(Double(screen.widthPx), Double(UIScreen.main.bounds.width * UIScreen.main.scale), accuracy: 1)
    XCTAssertEqual(Double(screen.heightPx), Double(UIScreen.main.bounds.height * UIScreen.main.scale), accuracy: 1)
    let settings = await device.displaySettings()
    XCTAssertEqual(
      settings,
      DisplaySettings(
        textSize: SystemDevice.textSize(UIApplication.shared.preferredContentSizeCategory),
        isDark: UITraitCollection.current.userInterfaceStyle == .dark,
        isHighContrast: UIAccessibility.isDarkerSystemColorsEnabled,
        reducesMotion: UIAccessibility.isReduceMotionEnabled))
  }

  /// The sizes of body text that iOS itself uses.
  @MainActor
  func testTextSizesAreThoseOfIOS() {
    let sizes: [UIContentSizeCategory] = [
      .extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge, .extraExtraExtraLarge,
      .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge, .accessibilityExtraExtraLarge,
      .accessibilityExtraExtraExtraLarge,
    ]
    for size in sizes {
      let traits = UITraitCollection(preferredContentSizeCategory: size)
      let body = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .body, compatibleWith: traits)
      XCTAssertEqual(SystemDevice.textSize(size), Int(body.pointSize), size.rawValue)
    }
    XCTAssertEqual(SystemDevice.textSize(.unspecified), 17)
  }

  // MARK: - Apple's reports about ads

  func testTheInfoPlistIsReadByType() {
    XCTAssertEqual(device.infoText("CFBundleIdentifier"), Bundle.main.bundleIdentifier)
    XCTAssertNil(device.infoText("CFBundleURLTypes"), "a list")
    XCTAssertNil(device.infoText("NSAdvertisingAttributionReportEndpoint"), "this app asks for no copies")
    XCTAssertTrue(device.hasInfo("CFBundleURLTypes"))
    XCTAssertFalse(device.hasInfo("NSAdvertisingAttributionReportEndpoint"))
    XCTAssertEqual(device.infoSwitch("LSRequiresIPhoneOS"), true)
    XCTAssertNil(device.infoSwitch("CFBundleIdentifier"), "a text")
    XCTAssertNil(device.infoSwitch("FacebookSKAdNetworkReportEnabled"))
  }

  func testClassesAreFoundByName() {
    XCTAssertTrue(device.hasClass("SKAdNetwork"))
    XCTAssertFalse(device.hasClass("ADJSKAdNetwork"))
    XCTAssertNil(OtherAdSDK.inApp(device))
    // One of Swift, in a static library, as the list has them.
    XCTAssertTrue(device.hasClass("AdtoSDK.AppleAdReports"))
    XCTAssertFalse(device.hasClass("AppleAdReports"))
  }

  func testASavedSwitchIsReadByType() {
    let key = "app.adto.test.switch"
    defer { UserDefaults.standard.removeObject(forKey: key) }
    XCTAssertNil(device.savedSwitch(key))
    for value in [true, false] {
      UserDefaults.standard.set(value, forKey: key)
      XCTAssertEqual(device.savedSwitch(key), value)
    }
    UserDefaults.standard.set("YES", forKey: key)
    XCTAssertNil(device.savedSwitch(key), "a text")
  }

  /// What the simulator says to it is Apple's business, but it has to answer.
  func testTheCallToAppleEndsAndIsNotMadeWithoutPermission() async {
    let refused = await device.startAdReports { false }
    XCTAssertEqual(refused, .notCalled)
    let asked = Locked(0)
    let answer = await device.startAdReports {
      asked.withLock { $0 += 1 }
      return true
    }
    print("startAdReports on this simulator: \(answer)")
    XCTAssertNotEqual(answer, .notCalled)
    XCTAssertEqual(asked.withLock { $0 }, 1)
  }

  // MARK: - Threads

  /// The reads that can block answer while the main thread is busy, so they
  /// don't run on it.
  @MainActor
  func testBlockingReadsDoNotNeedTheMainThread() {
    UIPasteboard.general.url = URL(string: "https://demo.adto.app/spring")
    let device = device
    let done = DispatchSemaphore(value: 0)
    let link = Locked<String?>(nil)
    Task.detached(priority: .userInitiated) {
      _ = await device.appInfo()
      _ = await device.installDates()
      _ = await device.pasteboardHasLink()
      _ = await device.pasteboardChangeCount()
      let read = await device.readPasteboardLink()
      link.withLock { $0 = read }
      _ = await device.clearPasteboard()
      _ = await device.connectionType()
      done.signal()
    }
    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
    XCTAssertEqual(link.withLock { $0 }, "https://demo.adto.app/spring")
  }

  // MARK: - Apple Ads

  func testThereIsNoAppleAdsTokenOnTheSimulator() async {
    let token = await device.appleAdsToken()
    XCTAssertNil(token)
  }
}

/// The test app's Keychain, with the names written out: they must never change.
private enum Keychain {
  private static func query(_ account: String?) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "app.adto.sdk",
    ]
    if let account { query[kSecAttrAccount as String] = account }
    return query
  }

  static func empty() {
    SecItemDelete(query(nil) as CFDictionary)
  }

  static func add(_ value: String, account: String) {
    var item = query(account)
    item[kSecValueData as String] = Data(value.utf8)
    XCTAssertEqual(SecItemAdd(item as CFDictionary, nil), errSecSuccess)
  }

  private static func item(_ account: String) -> [String: Any]? {
    var query = query(account)
    query[kSecReturnData as String] = true
    query[kSecReturnAttributes as String] = true
    var result: CFTypeRef?
    SecItemCopyMatching(query as CFDictionary, &result)
    return result as? [String: Any]
  }

  static func value(_ account: String) -> String? {
    (item(account)?[kSecValueData as String] as? Data).map { String(decoding: $0, as: UTF8.self) }
  }

  static func accessibility(_ account: String) -> String? {
    item(account)?[kSecAttrAccessible as String] as? String
  }
}
