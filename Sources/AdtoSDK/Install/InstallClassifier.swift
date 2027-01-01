/// Whether the app is new on this phone. The server never looks for a tap behind an
/// update: that user was there before the app had this SDK.
enum InstallClassifier {
  /// An update within a day of the install still counts as the install.
  static let bufferMs: Int64 = 24 * 3_600_000

  /// - Returns: `install`, `update` or `reinstall`, or nil when the phone told no
  ///   dates.
  static func state(_ dates: InstallDates) -> String? {
    if let first = dates.firstInstallMs, let documents = dates.documentsCreatedMs, documents - first > bufferMs {
      return "reinstall"
    }
    if let executable = dates.executableCreatedMs, let library = dates.libraryCreatedMs {
      return executable - library > bufferMs ? "update" : "install"
    }
    return dates.documentsCreatedMs != nil || dates.libraryCreatedMs != nil ? "install" : nil
  }

  /// Whether the phone shows that the app itself is new on it, for what only a new install
  /// may do by default. Stricter than `state`: the build must not be newer than the app's
  /// folders by more than the buffer, and a missing date of the build or Library is no
  /// evidence. Documents can be the older of the two folders, as on a phone that was restored
  /// from a backup; without its date the others decide. A reinstall is new too, but not an
  /// update that came after one.
  static func isNew(_ dates: InstallDates?) -> Bool {
    guard let executable = dates?.executableCreatedMs, let library = dates?.libraryCreatedMs else { return false }
    return executable - min(library, dates?.documentsCreatedMs ?? library) <= bufferMs
  }

  /// What a build may be newer than the app's folders in a new install, for what nobody can take
  /// back. iOS gives the file of the build the date on which it was made, or at the latest that of
  /// the download.
  static let shortBufferMs: Int64 = 3_600_000

  /// The same with an hour for the day, and only when the phone told all the dates. A new install
  /// needs no more, and an update later on its first day is not one. An update that was built
  /// before the install can't be told from a new install.
  static func isSurelyNew(_ dates: InstallDates?) -> Bool {
    guard let executable = dates?.executableCreatedMs, let library = dates?.libraryCreatedMs,
      let documents = dates?.documentsCreatedMs
    else { return false }
    return executable - min(library, documents) <= shortBufferMs
  }
}
