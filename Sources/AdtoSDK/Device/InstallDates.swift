/// The dates that tell a first install, an update and a reinstall apart, in
/// milliseconds since 1970.
struct InstallDates: Equatable, Sendable {
  /// Moves when the app is updated.
  var executableCreatedMs: Int64?
  /// Made at the install, kept by updates.
  var libraryCreatedMs: Int64?
  var documentsCreatedMs: Int64?
  /// Kept in the Keychain, so it stays after the app is deleted.
  var firstInstallMs: Int64?
  var latestInstallMs: Int64?
}

extension InstallDates {
  /// - Parameter loose: what `AdtoInstallDates.collect()` returns.
  init(loose: [String: Any]) {
    executableCreatedMs = LooseValue.epochMs(loose["executableCtime"])
    libraryCreatedMs = LooseValue.epochMs(loose["libraryCtime"])
    documentsCreatedMs = LooseValue.epochMs(loose["documentsCtime"])
    firstInstallMs = LooseValue.epochMs(loose["keychainFirstInstall"])
    latestInstallMs = LooseValue.epochMs(loose["keychainLatestInstall"])
  }
}
