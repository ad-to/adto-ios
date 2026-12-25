/// The device id that survives a reinstall. The same rule as
/// `AdtoDevice.deviceId(persist: true)` in the shared files, which reads the
/// Keychain and UIKit in one call on one thread. Here they are apart, so the
/// Keychain can be read off the main thread and UIKit on it.
enum DeviceID {
  /// The Keychain entry, the same in every AdTo SDK. Renaming it would give
  /// every existing phone a new id.
  static let account = "device_id"

  enum Stored: Equatable, Sendable {
    case value(String)
    case absent
    /// There may be a value that can't be read now, so nothing is stored.
    case unreadable
  }

  /// - Parameters:
  ///   - stored: the Keychain entry; nil when the read was cancelled.
  ///   - vendorID: identifierForVendor.
  ///   - store: adds the entry, and leaves one that is already there.
  static func persisted(
    stored: () async -> Stored?,
    vendorID: () async -> String?,
    store: (String) async -> Void
  ) async -> String? {
    guard let stored = await stored() else { return nil }
    if case .value(let id) = stored { return id }
    let id = await vendorID()
    if stored == .absent, let id { await store(id) }
    return id
  }
}
