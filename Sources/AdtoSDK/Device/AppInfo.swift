import Foundation

/// The app this SDK is part of, with the same values as in the Flutter SDK.
struct AppInfo: Equatable, Sendable {
  var bundleID: String?
  var name: String?
  /// CFBundleShortVersionString, such as "2.4.0".
  var version: String?
  /// CFBundleVersion, such as "118".
  var buildNumber: String?
  /// Where the app came from: `com.apple`, `com.apple.testflight` or
  /// `com.apple.simulator`.
  var installer: String?
  /// When the app's Documents folder was made.
  var installedMs: Int64?
  /// When the app itself was last changed.
  var updatedMs: Int64?
}

extension AppInfo {
  /// - Parameter lookup: the value of a key in the app's Info.plist.
  init(
    bundleID: String?,
    lookup: (String) -> Any?,
    receiptPath: String?,
    installed: Date?,
    updated: Date?
  ) {
    self.bundleID = LooseValue.text(bundleID)
    name = LooseValue.text(lookup("CFBundleDisplayName")) ?? LooseValue.text(lookup("CFBundleName"))
    version = LooseValue.text(lookup("CFBundleShortVersionString"))
    buildNumber = LooseValue.text(lookup("CFBundleVersion"))
    installer = Self.installer(receiptPath: receiptPath)
    installedMs = LooseValue.epochMs(installed)
    updatedMs = LooseValue.epochMs(updated)
  }

  private static func installer(receiptPath: String?) -> String {
    let path = receiptPath ?? ""
    if path.contains("CoreSimulator") { return "com.apple.simulator" }
    if path.contains("sandboxReceipt") { return "com.apple.testflight" }
    return "com.apple"
  }

  /// Blocks its thread for a moment (two file dates).
  static func read(from bundle: Bundle, files: FileManager = .default) -> AppInfo {
    let documents = files.urls(for: .documentDirectory, in: .userDomainMask).first
    let installed = documents.flatMap { try? files.attributesOfItem(atPath: $0.path)[.creationDate] as? Date }
    let updated = try? files.attributesOfItem(atPath: bundle.bundlePath)[.modificationDate] as? Date
    return AppInfo(
      bundleID: bundle.bundleIdentifier,
      lookup: bundle.object(forInfoDictionaryKey:),
      receiptPath: bundle.appStoreReceiptURL?.path,
      installed: installed,
      updated: updated
    )
  }
}
