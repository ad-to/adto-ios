/// Everything the SDK asks the phone. The rest of the SDK knows only this
/// protocol, so tests can use a fake phone.
///
/// - No call blocks the thread it is made on, and none of them throws: what
///   can't be read is nil.
/// - Every `async` call also answers nil (false for `clearPasteboard`) as soon
///   as its task is cancelled, even when the phone has not answered. So a time
///   limit works: the paste question can stay open for minutes.
protocol DeviceAccess: Sendable {
  func appInfo() async -> AppInfo?

  /// The first call on a phone also stores the first install date in the
  /// Keychain.
  func installDates() async -> InstallDates?

  /// identifierForVendor. With `persisted`, the first one is kept in the
  /// Keychain and returned from then on, also after a reinstall.
  func deviceID(persisted: Bool) async -> String?

  /// How this process was started. Read it while the app is launching:
  /// `isPrewarmed` is gone once launching has finished.
  @MainActor func launchInfo() -> LaunchInfo

  /// The app's own URL schemes from its Info.plist.
  func urlSchemes() -> [String]

  /// A text in the app's Info.plist, and nil for a value of another type.
  func infoText(_ key: String) -> String?

  /// Whether the app's Info.plist has this key, with a value of any type.
  func hasInfo(_ key: String) -> Bool

  /// A Boolean in the app's Info.plist, and nil for a value of another type.
  func infoSwitch(_ key: String) -> Bool?

  /// A Boolean in the app's own UserDefaults, and nil for a value of another type.
  func savedSwitch(_ key: String) -> Bool?

  /// Whether the app has a class with this name. One of Swift is `Module.Name`.
  func hasClass(_ name: String) -> Bool

  /// Whether the pasteboard has a link. iOS asks the user nothing for this.
  func pasteboardHasLink() async -> Bool?

  /// Changes each time something is copied. iOS asks the user nothing for this.
  func pasteboardChangeCount() async -> Int?

  /// The link on the pasteboard. From iOS 16 this shows the paste question
  /// when another app copied the link, and waits for the answer.
  func readPasteboardLink() async -> String?

  /// Empties the pasteboard. False when that was not done.
  func clearPasteboard() async -> Bool

  /// Sets the conversion value of this install to 0, without a coarse value and without a lock.
  /// Unlike the other calls it goes on when its task is cancelled.
  ///
  /// - Parameter isAllowed: asked once, directly before the call to iOS.
  func startAdReports(if isAllowed: @escaping @Sendable () -> Bool) async -> AdReportsAnswer

  /// The Apple Ads attribution token. Always nil on the simulator.
  func appleAdsToken() async -> String?

  func connectionType() async -> ConnectionType?

  /// The phone's first language, such as `en_US` or `zh_Hans_CN`. Not the one
  /// this app is shown in.
  func language() -> String?

  /// Such as "17.5.1".
  func osVersion() async -> String?

  func hardware() async -> Hardware?

  /// The size of the app's window, which is the whole screen on an iPhone.
  func screen() async -> Screen?

  func displaySettings() async -> DisplaySettings?
}

/// How `startAdReports` ended.
enum AdReportsAnswer: Equatable, Sendable {
  /// It was not allowed any more, and iOS was not called.
  case notCalled
  case registered
  /// Before iOS 15.4 there is only a method that Apple has deprecated, and it was not called.
  case tooOld
  /// - Parameter error: its domain and its code, which name nobody.
  case failed(_ error: String)
}
