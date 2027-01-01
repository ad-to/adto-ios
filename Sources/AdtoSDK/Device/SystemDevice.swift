#if canImport(UIKit)
internal import AdtoShared
import Foundation
import StoreKit
import UIKit

/// The real phone: the shared files, with types.
struct SystemDevice: DeviceAccess {
  /// One Keychain call at a time, for the whole app. Of two first reads side by
  /// side, only one can store the install dates; the other would report none.
  private static let keychain = DispatchQueue(label: "app.adto.sdk.keychain", qos: .userInitiated)

  func appInfo() async -> AppInfo? {
    await offMain { AppInfo.read(from: .main) }
  }

  func installDates() async -> InstallDates? {
    await offMain(on: Self.keychain) { InstallDates(loose: SharedReads.installDates()) }
  }

  func deviceID(persisted: Bool) async -> String? {
    guard persisted else { return await vendorID() }
    return await DeviceID.persisted(
      stored: {
        await offMain(on: Self.keychain) { DeviceID.Stored(SharedReads.keychainValue(DeviceID.account)) }
      },
      vendorID: vendorID,
      store: { id in
        _ = await offMain(on: Self.keychain) { SharedReads.addKeychainValue(id, account: DeviceID.account) }
      }
    )
  }

  private func vendorID() async -> String? {
    await onMain { SharedReads.vendorID() }
  }

  @MainActor
  func launchInfo() -> LaunchInfo {
    let app = Self.runningApp
    return LaunchInfo(
      appState: app.flatMap { LaunchInfo.AppState($0.applicationState) },
      isPrewarmed: LaunchInfo.isPrewarmed(environment: ProcessInfo.processInfo.environment),
      isProtectedDataAvailable: app?.isProtectedDataAvailable
    )
  }

  func urlSchemes() -> [String] {
    SharedReads.urlSchemes()
  }

  func infoText(_ key: String) -> String? {
    Bundle.main.object(forInfoDictionaryKey: key) as? String
  }

  func hasInfo(_ key: String) -> Bool {
    Bundle.main.object(forInfoDictionaryKey: key) != nil
  }

  func infoSwitch(_ key: String) -> Bool? {
    Bundle.main.object(forInfoDictionaryKey: key) as? Bool
  }

  func savedSwitch(_ key: String) -> Bool? {
    UserDefaults.standard.object(forKey: key) as? Bool
  }

  func hasClass(_ name: String) -> Bool {
    NSClassFromString(name) != nil
  }

  func startAdReports(if isAllowed: @escaping @Sendable () -> Bool) async -> AdReportsAnswer {
    guard #available(iOS 15.4, *) else { return .tooOld }
    let answer = Answer<AdReportsAnswer>()
    // Apple does not say whether the call blocks.
    DispatchQueue.global(qos: .userInitiated).async {
      guard isAllowed() else {
        answer.give(.notCalled)
        return
      }
      SKAdNetwork.updatePostbackConversionValue(0) { error in
        let error = error.map { $0 as NSError }
        answer.give(error.map { .failed("\($0.domain) \($0.code)") } ?? .registered)
      }
    }
    return await answer.value() ?? .notCalled
  }

  func pasteboardHasLink() async -> Bool? {
    await offMain { SharedReads.pasteboardHasLink() }
  }

  func pasteboardChangeCount() async -> Int? {
    await offMain { SharedReads.pasteboardChangeCount() }
  }

  func readPasteboardLink() async -> String? {
    await offMain { SharedReads.readPasteboardLink() }
  }

  func clearPasteboard() async -> Bool {
    await offMain { SharedReads.clearPasteboard() } ?? false
  }

  func appleAdsToken() async -> String? {
    await firstAnswer { answer in
      SharedReads.appleAdsToken { answer.give($0) }
    }
  }

  func connectionType() async -> ConnectionType? {
    await ConnectionType.current()
  }

  func language() -> String? {
    Locale.preferredLanguages.first.flatMap(PhoneLanguage.text)
  }

  func osVersion() async -> String? {
    await onMain { UIDevice.current.systemVersion }
  }

  func hardware() async -> Hardware? {
    await onMain { Hardware(model: Self.model, deviceName: UIDevice.current.model, isPhysical: Self.isPhysical) }
  }

  func screen() async -> Screen? {
    await onMain {
      // Not `nativeBounds`: with Display Zoom it is not what a web page sees,
      // and the server compares the two.
      let window = Self.keyWindow
      let screen = window?.screen ?? UIScreen.main
      return Screen(points: window?.bounds.size ?? screen.bounds.size, scale: screen.scale)
    }
  }

  func displaySettings() async -> DisplaySettings? {
    await onMain {
      let app = Self.runningApp
      let traits = Self.keyWindow?.traitCollection ?? UIScreen.main.traitCollection
      return DisplaySettings(
        textSize: Self.textSize(app?.preferredContentSizeCategory ?? traits.preferredContentSizeCategory),
        isDark: traits.userInterfaceStyle == .dark,
        isHighContrast: UIAccessibility.isDarkerSystemColorsEnabled,
        reducesMotion: UIAccessibility.isReduceMotionEnabled
      )
    }
  }

  /// Such as "iPhone16,1"; on the simulator the model it stands for.
  private static var model: String? {
    if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
    var system = utsname()
    guard uname(&system) == 0 else { return nil }
    let bytes = withUnsafeBytes(of: system.machine) { Array($0.prefix { $0 != 0 }) }
    return LooseValue.text(String(decoding: bytes, as: UTF8.self))
  }

  private static var isPhysical: Bool {
    #if targetEnvironment(simulator)
    false
    #else
    true
    #endif
  }

  /// The size of body text in points. The same table as in the Flutter SDK.
  static func textSize(_ category: UIContentSizeCategory) -> Int {
    switch category {
    case .extraSmall: 14
    case .small: 15
    case .medium: 16
    case .large: 17
    case .extraLarge: 19
    case .extraExtraLarge: 21
    case .extraExtraExtraLarge: 23
    case .accessibilityMedium: 28
    case .accessibilityLarge: 33
    case .accessibilityExtraLarge: 40
    case .accessibilityExtraExtraLarge: 47
    case .accessibilityExtraExtraExtraLarge: 53
    default: 17
    }
  }

  @MainActor
  private static var keyWindow: UIWindow? {
    let scenes = runningApp?.connectedScenes.compactMap { $0 as? UIWindowScene } ?? []
    let active = scenes.first { $0.activationState == .foregroundActive }
    return active?.keyWindow ?? scenes.lazy.compactMap(\.keyWindow).first
  }

  /// `UIApplication.shared` says it is never nil, but it is before UIKit has
  /// started: in `init()` of a SwiftUI `App`, where apps start this SDK. By
  /// name, because code that is also built for app extensions can't name it.
  @MainActor
  static var runningApp: UIApplication? {
    UIApplication.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue() as? UIApplication
  }
}

extension DeviceID.Stored {
  fileprivate init(_ value: SharedReads.KeychainValue) {
    switch value {
    case .value(let id): self = .value(id)
    case .absent: self = .absent
    case .unreadable: self = .unreadable
    }
  }
}

extension LaunchInfo.AppState {
  fileprivate init?(_ state: UIApplication.State) {
    switch state {
    case .active: self = .active
    case .inactive: self = .inactive
    case .background: self = .background
    @unknown default: return nil
    }
  }
}
#endif
