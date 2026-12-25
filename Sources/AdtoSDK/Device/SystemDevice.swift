#if canImport(UIKit)
internal import AdtoShared
import Foundation
import UIKit

/// The real phone: the shared files, with types.
struct SystemDevice: DeviceAccess {
  func appInfo() async -> AppInfo? {
    await offMain { AppInfo.read(from: .main) }
  }

  func installDates() async -> InstallDates? {
    await offMain { InstallDates(loose: SharedReads.installDates()) }
  }

  func deviceID(persisted: Bool) async -> String? {
    guard persisted else { return await vendorID() }
    return await DeviceID.persisted(
      stored: { await offMain { DeviceID.Stored(SharedReads.keychainValue(DeviceID.account)) } },
      vendorID: vendorID,
      store: { id in _ = await offMain { SharedReads.addKeychainValue(id, account: DeviceID.account) } }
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

  /// `UIApplication.shared` says it is never nil, but it is before UIKit has
  /// started: in `init()` of a SwiftUI `App`, where apps start this SDK.
  @MainActor
  private static var runningApp: UIApplication? {
    UIApplication.perform(#selector(getter: UIApplication.shared))?.takeUnretainedValue() as? UIApplication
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
