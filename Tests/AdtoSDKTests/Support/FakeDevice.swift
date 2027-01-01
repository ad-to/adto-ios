import Foundation

@testable import AdtoSDK

/// A phone whose every answer the test can set, and hold back.
final class FakeDevice: DeviceAccess {
  enum Read: Hashable, Sendable {
    case appInfo, installDates, deviceID, pasteboardHasLink, pasteboardChangeCount, pasteboardLink, clearPasteboard
    case appleAdsToken, connectionType, osVersion, hardware, screen, displaySettings
    /// Directly before the call that starts Apple's reports about ads, and the call itself.
    case beforeAdReports, adReports
  }

  struct Values: Sendable {
    var appInfo: AppInfo? = AppInfo(
      bundleID: "app.adto.harness", name: "Harness", version: "1.0.0", buildNumber: "1", installer: "com.apple",
      installedMs: 1_798_000_000_000, updatedMs: 1_798_000_000_000)
    var installDates: InstallDates? = InstallDates(
      executableCreatedMs: 1_798_000_000_000, libraryCreatedMs: 1_798_000_000_000,
      documentsCreatedMs: 1_798_000_000_000, firstInstallMs: 1_798_000_000_000, latestInstallMs: 1_798_000_000_000)
    /// `identifierForVendor`.
    var vendorID: String? = "0A1B2C3D-0000-4000-8000-000000000001"
    /// In the Keychain. The first persisted read puts the vendor id there.
    var keychainID: String?
    var launchInfo = LaunchInfo(appState: .active, isPrewarmed: false, isProtectedDataAvailable: true)
    var urlSchemes: [String] = []
    /// In the Info.plist.
    var infoTexts: [String: String] = [:]
    var infoSwitches: [String: Bool] = [:]
    /// In the UserDefaults of the app.
    var savedSwitches: [String: Bool] = [:]
    /// Of other SDKs in the app.
    var classes: Set<String> = []
    var adReports = AdReportsAnswer.registered
    /// Nil: nothing was copied.
    var pasteboardLink: String?
    var pasteboardChangeCount: Int? = 1
    var appleAdsToken: String?
    var connectionType: ConnectionType? = .wifi
    var language: String? = "en_US"
    var osVersion: String? = "17.5.1"
    var hardware: Hardware? = Hardware(model: "iPhone16,1", kind: .phone, isPhysical: true)
    var screen: Screen? = Screen(widthPx: 1179, heightPx: 2556, density: 3)
    var displaySettings: DisplaySettings? = DisplaySettings(
      textSize: 17, isDark: false, isHighContrast: false, reducesMotion: false)
  }

  private struct State {
    var values = Values()
    var reads: [Read] = []
    var answered: [Read] = []
    var holds: [Read: Hold] = [:]
  }

  private let state = Locked(State())

  var values: Values {
    get { state.withLock { $0.values } }
    set { state.withLock { $0.values = newValue } }
  }

  /// Every read, in the order in which they were asked for.
  var reads: [Read] { state.withLock { $0.reads } }

  /// Those of them that the phone really did: they were not cancelled before.
  var answered: [Read] { state.withLock { $0.answered } }

  /// From now on this read answers only after `release`.
  func hold(_ read: Read) -> Hold {
    let hold = Hold()
    state.withLock { $0.holds[read] = hold }
    return hold
  }

  /// Like the real phone: nil as soon as the task is cancelled.
  private func answer<Value: Sendable>(_ read: Read, _ value: (inout Values) -> Value?) async -> Value? {
    let hold = state.withLock { state in
      state.reads.append(read)
      return state.holds[read]
    }
    await hold?.wait()
    guard !Task.isCancelled else { return nil }
    return state.withLock { state in
      state.answered.append(read)
      return value(&state.values)
    }
  }

  func appInfo() async -> AppInfo? { await answer(.appInfo) { $0.appInfo } }
  func installDates() async -> InstallDates? { await answer(.installDates) { $0.installDates } }

  func deviceID(persisted: Bool) async -> String? {
    await answer(.deviceID) { values in
      guard persisted else { return values.vendorID }
      values.keychainID = values.keychainID ?? values.vendorID
      return values.keychainID
    }
  }

  @MainActor func launchInfo() -> LaunchInfo { values.launchInfo }
  func urlSchemes() -> [String] { values.urlSchemes }
  func infoText(_ key: String) -> String? { values.infoTexts[key] }
  func hasInfo(_ key: String) -> Bool { infoText(key) != nil || infoSwitch(key) != nil }
  func infoSwitch(_ key: String) -> Bool? { values.infoSwitches[key] }
  func savedSwitch(_ key: String) -> Bool? { values.savedSwitches[key] }
  func hasClass(_ name: String) -> Bool { values.classes.contains(name) }

  func startAdReports(if isAllowed: @escaping @Sendable () -> Bool) async -> AdReportsAnswer {
    _ = await answer(.beforeAdReports) { _ in true }
    guard isAllowed() else { return .notCalled }
    return await answer(.adReports) { $0.adReports } ?? .notCalled
  }

  func pasteboardHasLink() async -> Bool? { await answer(.pasteboardHasLink) { $0.pasteboardLink != nil } }
  func pasteboardChangeCount() async -> Int? { await answer(.pasteboardChangeCount) { $0.pasteboardChangeCount } }
  func readPasteboardLink() async -> String? { await answer(.pasteboardLink) { $0.pasteboardLink } }

  func clearPasteboard() async -> Bool {
    await answer(.clearPasteboard) { values in
      values.pasteboardLink = nil
      values.pasteboardChangeCount = values.pasteboardChangeCount.map { $0 + 1 }
      return true
    } ?? false
  }

  func appleAdsToken() async -> String? { await answer(.appleAdsToken) { $0.appleAdsToken } }
  func connectionType() async -> ConnectionType? { await answer(.connectionType) { $0.connectionType } }
  func language() -> String? { values.language }
  func osVersion() async -> String? { await answer(.osVersion) { $0.osVersion } }
  func hardware() async -> Hardware? { await answer(.hardware) { $0.hardware } }
  func screen() async -> Screen? { await answer(.screen) { $0.screen } }
  func displaySettings() async -> DisplaySettings? { await answer(.displaySettings) { $0.displaySettings } }
}

final class FakeLog: Logger {
  private let state = Locked((isDebug: false, warnings: [String](), debug: [String]()))

  var warnings: [String] { state.withLock { $0.warnings } }
  /// What debug logging printed. Empty while it is off.
  var debugLines: [String] { state.withLock { $0.debug } }

  func setDebug(_ isOn: Bool) { state.withLock { $0.isDebug = isOn } }
  func warn(_ text: String) { state.withLock { $0.warnings.append(text) } }

  func debug(_ text: @autoclosure () -> String) {
    guard state.withLock({ $0.isDebug }) else { return }
    let text = text()
    state.withLock { $0.debug.append(text) }
  }
}
