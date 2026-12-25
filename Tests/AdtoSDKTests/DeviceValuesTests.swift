import Foundation
import Network
import XCTest

@testable import AdtoSDK

final class DeviceValuesTests: XCTestCase {
  // MARK: - Install dates

  func testInstallDatesFromTheSharedNames() {
    let dates = InstallDates(loose: [
      "executableCtime": Int64(1), "libraryCtime": Int64(2), "documentsCtime": Int64(3),
      "keychainFirstInstall": Int64(4), "keychainLatestInstall": Int64(5),
    ])
    XCTAssertEqual(
      dates,
      InstallDates(
        executableCreatedMs: 1, libraryCreatedMs: 2, documentsCreatedMs: 3, firstInstallMs: 4, latestInstallMs: 5))
  }

  func testAWrongInstallDateLeavesTheOthers() {
    let dates = InstallDates(loose: [
      "executableCtime": "yesterday", "libraryCtime": Int64(2), "documentsCtime": ["ms": 3],
      "keychainFirstInstall": NSNull(), "unknown": 6,
    ])
    XCTAssertEqual(dates, InstallDates(libraryCreatedMs: 2))
    XCTAssertEqual(InstallDates(loose: [:]), InstallDates())
  }

  // MARK: - App

  private func app(_ info: [String: Any], receipt: String? = nil) -> AppInfo {
    AppInfo(bundleID: "app.example", lookup: { info[$0] }, receiptPath: receipt, installed: nil, updated: nil)
  }

  func testAppInfo() {
    let info = AppInfo(
      bundleID: "app.example",
      lookup: {
        [
          "CFBundleDisplayName": "Shop", "CFBundleName": "ShopTarget", "CFBundleShortVersionString": "2.4.0",
          "CFBundleVersion": "118",
        ][$0]
      },
      receiptPath: "/var/mobile/Containers/Data/Application/1/StoreKit/receipt",
      installed: Date(timeIntervalSince1970: 1_760_000_000.25),
      updated: Date(timeIntervalSince1970: 1_770_000_000))
    XCTAssertEqual(
      info,
      AppInfo(
        bundleID: "app.example", name: "Shop", version: "2.4.0", buildNumber: "118", installer: "com.apple",
        installedMs: 1_760_000_000_250, updatedMs: 1_770_000_000_000))
  }

  func testAppInfoWithMissingAndWrongValues() {
    XCTAssertEqual(app([:]), AppInfo(bundleID: "app.example", installer: "com.apple"))
    let wrong = app([
      "CFBundleDisplayName": 7, "CFBundleName": "ShopTarget", "CFBundleShortVersionString": ["2.4.0"],
      "CFBundleVersion": 118,
    ])
    XCTAssertEqual(wrong, AppInfo(bundleID: "app.example", name: "ShopTarget", installer: "com.apple"))
  }

  func testTheInstallerComesFromTheReceipt() {
    XCTAssertEqual(app([:], receipt: "/a/StoreKit/sandboxReceipt").installer, "com.apple.testflight")
    XCTAssertEqual(
      app([:], receipt: "/Users/me/Library/Developer/CoreSimulator/Devices/1/StoreKit/sandboxReceipt").installer,
      "com.apple.simulator")
  }

  // MARK: - Launch

  func testPrewarmed() {
    XCTAssertTrue(LaunchInfo.isPrewarmed(environment: ["ActivePrewarm": "1"]))
    XCTAssertFalse(LaunchInfo.isPrewarmed(environment: ["ActivePrewarm": "0"]))
    XCTAssertFalse(LaunchInfo.isPrewarmed(environment: [:]))
  }

  // MARK: - Connection

  func testConnectionType() {
    func type(_ kinds: NWInterface.InterfaceType..., isConnected: Bool = true) -> String? {
      ConnectionType(isConnected: isConnected, uses: kinds.contains)?.rawValue
    }
    XCTAssertEqual(type(.wifi), "wifi")
    XCTAssertEqual(type(.cellular), "cellular")
    XCTAssertEqual(type(.wiredEthernet), "ethernet")
    XCTAssertEqual(type(.wifi, .cellular), "cellular")
    XCTAssertEqual(type(.wifi, isConnected: false), "none")
    XCTAssertNil(type(.other))
    XCTAssertNil(type())
  }

  /// The answer depends on the machine. What counts is that there is one, also
  /// when there is no time to wait for the system.
  func testAskingForTheConnectionEnds() async {
    _ = await ConnectionType.current()
    _ = await ConnectionType.current(limit: 0)
  }

  // MARK: - Device id

  /// What the rule returns and what it stores.
  private func deviceID(stored: DeviceID.Stored?, vendorID: String?) async -> (id: String?, added: [String]) {
    var added: [String] = []
    let id = await DeviceID.persisted(stored: { stored }, vendorID: { vendorID }, store: { added.append($0) })
    return (id, added)
  }

  func testTheStoredDeviceIDWins() async {
    let result = await deviceID(stored: .value("OLD"), vendorID: "NEW")
    XCTAssertEqual(result.id, "OLD")
    XCTAssertEqual(result.added, [])
  }

  func testTheFirstDeviceIDIsStored() async {
    let result = await deviceID(stored: .absent, vendorID: "NEW")
    XCTAssertEqual(result.id, "NEW")
    XCTAssertEqual(result.added, ["NEW"])
  }

  func testNothingIsStoredWhileTheKeychainIsLocked() async {
    let result = await deviceID(stored: .unreadable, vendorID: "NEW")
    XCTAssertEqual(result.id, "NEW")
    XCTAssertEqual(result.added, [])
  }

  func testNothingIsStoredWithoutAVendorIDOrAfterACancelledRead() async {
    let noID = await deviceID(stored: .absent, vendorID: nil)
    XCTAssertNil(noID.id)
    XCTAssertEqual(noID.added, [])
    let cancelled = await deviceID(stored: nil, vendorID: "NEW")
    XCTAssertNil(cancelled.id)
    XCTAssertEqual(cancelled.added, [])
  }

  // MARK: - Phone

  /// The form in which a web page's language reaches the server too.
  func testLanguage() {
    let cases: [String: String?] = [
      "en-US": "en_US", "en": "en", "zh-Hans-CN": "zh_Hans_CN", "ZH-hant-tw": "zh_Hant_TW", "es-419": "es_419",
      "iw-IL": "he_IL", "in": "id", "de-DD": "de_DE", "de_DE": "de_DE", "ar-AE-u-nu-latn": "ar_AE",
      "": nil, "x": nil, "12-DE": nil, "Deutsch und so": nil,
    ]
    for (tag, text) in cases { XCTAssertEqual(PhoneLanguage.text(tag), text, tag) }
  }

  func testHardware() {
    XCTAssertEqual(
      Hardware(model: "iPad14,1", deviceName: "iPad", isPhysical: true),
      Hardware(model: "iPad14,1", manufacturer: "Apple", kind: .tablet, cpu: "arm64", isPhysical: true))
    XCTAssertEqual(Hardware(model: nil, deviceName: "iPhone", isPhysical: false).kind, .phone)
  }

  func testScreen() {
    XCTAssertEqual(
      Screen(points: CGSize(width: 393, height: 852), scale: 3), Screen(widthPx: 1179, heightPx: 2556, density: 3))
    // Rounded, never cut off.
    XCTAssertEqual(Screen(points: CGSize(width: 360.6, height: 780.3), scale: 1)?.widthPx, 361)
    for (size, scale) in [
      (CGSize.zero, 3.0), (CGSize(width: 1, height: CGFloat.infinity), 1), (CGSize(width: 9, height: 9), 0),
    ] {
      XCTAssertNil(Screen(points: size, scale: scale))
    }
  }
}
