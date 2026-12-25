#if canImport(UIKit)
internal import AdtoShared
import Foundation

extension StateDirectory {
  /// The app's state folder, the same one the other AdTo SDKs use on iOS.
  static let system = StateDirectory(
    parent: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
    excludeFromBackup: { SharedReads.excludeFromBackup($0) }
  )
}
#endif
