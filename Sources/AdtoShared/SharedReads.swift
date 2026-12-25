import Foundation
import UIKit

/// The door to the copied files. Their types are internal, so another module
/// can't see them, and they can't be changed here: this file is part of their
/// target and passes the calls on, visible in this package only. It decides
/// nothing.
package enum SharedReads {
  package static let keychainService = AdtoKeychain.service

  /// What the Keychain says about one entry.
  package enum KeychainValue: Sendable, Equatable {
    case value(String)
    case absent
    /// Locked (before the first unlock after a restart) or failing: there may
    /// be a value, so nothing may be written.
    case unreadable
  }

  /// Blocks its thread.
  package static func keychainValue(_ account: String) -> KeychainValue {
    switch AdtoKeychain.read(account) {
    case .value(let value): return .value(value)
    case .absent: return .absent
    case .locked, .error: return .unreadable
    }
  }

  /// Blocks its thread. Never replaces a value that is already there.
  package static func addKeychainValue(_ value: String, account: String) -> Bool {
    return AdtoKeychain.add(account, value)
  }

  /// identifierForVendor.
  @MainActor
  package static func vendorID() -> String? {
    return AdtoDevice.deviceId(persist: false)
  }

  /// Blocks its thread (file dates and the Keychain).
  package static func installDates() -> [String: Any] {
    return AdtoDevice.installDates()
  }

  /// Creates the folder when it is missing.
  package static func excludeFromBackup(_ path: String) -> Bool {
    return AdtoDevice.excludeFromBackup(path)
  }

  /// Reads off the main thread and answers on it.
  package static func appleAdsToken(_ completion: @escaping @Sendable (String?) -> Void) {
    AdtoDevice.attributionToken(completion)
  }

  /// No paste question.
  package static func pasteboardHasLink() -> Bool {
    return AdtoDevice.pasteboardHasUrl()
  }

  /// Blocks its thread until the user has answered the paste question.
  package static func readPasteboardLink() -> String? {
    return AdtoDevice.readPasteboardUrl()
  }

  package static func pasteboardChangeCount() -> Int {
    return AdtoDevice.pasteboardChangeCount()
  }

  package static func clearPasteboard() -> Bool {
    return AdtoDevice.clearPasteboard()
  }

  package static func urlSchemes() -> [String] {
    return AdtoDevice.urlSchemes()
  }
}
