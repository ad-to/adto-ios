/// Lets Apple's reports about ads begin for a new install, once.
///
/// Apple can send an app's developer copies of the postbacks that ad networks get. It does so only
/// after the app has set its conversion value for the first time. An app without another SDK for
/// ads never does, so this sets it to 0, which says no more than that the app was opened.
///
/// The call can't be taken back, and one that comes late can lower a value that something else in
/// the app has set since. So it is made at most once for each install: that it is about to happen
/// is saved first, and nothing after that calls again. When the process ends in the moment between
/// the two, the install has no reports. That is the better mistake of the two.
final class AppleAdReports {
  /// The key names of Apple. Either one asks for copies.
  static let endpointKeys = ["NSAdvertisingAttributionReportEndpoint", "AttributionCopyEndpoint"]
  /// How long the registration of the install waits for a call that is on its way. For the
  /// settings or for a yes it never waits.
  static let limitMs: Int64 = 500
  /// Apple takes the first value for 60 days after the install.
  static let maxAgeMs: Int64 = 60 * 86_400_000

  private unowned let core: Core
  private let store: InstallStateStore
  private var isCalling = false
  /// The tries to register the install that wait for the call.
  private var waiting: [Answer<Void>] = []

  init(_ core: Core, _ store: InstallStateStore) {
    self.core = core
    self.store = store
  }

  /// The error that belongs to `failed`.
  var error: String? { outcome == .failed ? store.current?.appleAdReportsError : nil }

  /// What the registration of the install says about it. Nil while nothing is decided, and when
  /// nobody knows how the call ended.
  var outcome: Outcome? {
    switch store.current?.appleAdReports {
    case .done(let outcome): outcome
    case .open, .called: nil
    case nil: hasEndpoint ? .notNew : .noEndpoint
    }
  }

  /// Ends with the call that is on its way. At once when there is none.
  func runningCall() -> Job<Void> {
    guard isCalling else { return {} }
    let end = Answer<Void>()
    waiting.append(end)
    return { await end.value() }
  }

  /// Runs whenever more can be known: a try to register the install began, collection went on, or
  /// the settings came. Does nothing for an install that is not new, or once it was decided.
  ///
  /// - Parameter answer: the settings that the server has just sent. Without them only those count
  ///   that are still fresh: the dashboard can have changed since an earlier launch.
  func decide(_ answer: SdkSettings? = nil) {
    // A file that can't be compared with this phone may be of another one.
    guard core.isCollecting, core.registrar?.isChecked == true, store.current?.appleAdReports == .open else { return }
    guard hasEndpoint else { return end(.noEndpoint) }
    if isTooLate { return end(.tooLate) }
    let isNamed = core.config?.appleAdReportsSetting
    let settings = answer ?? (core.serverSettings.isFresh ? core.serverSettings.current : nil)
    if isNamed == false || settings?.appleAdReports == false { return end(.off) }
    if isNamed == nil, let other = OtherAdSDK.inApp(core.seams.device) { return end(other.outcome) }
    // Without them the account may have said no. They call this again when they come.
    guard settings != nil else { return }
    call()
  }

  /// The server has the install, so it can be reached. When only fresh settings are missing they
  /// are asked for again: the first request had no connection, or failed. Joins one that still runs.
  func installRegistered() {
    if store.current?.appleAdReports == .open { core.serverSettings.refresh() }
  }

  private func end(_ outcome: Outcome, error: String? = nil) {
    store.change {
      $0.appleAdReports = .done(outcome)
      $0.appleAdReportsError = error
    }
    core.seams.log.debug("Apple's reports about ads: \(outcome.rawValue)\(error.map { " (\($0))" } ?? "")")
  }

  private func call() {
    guard let permit = core.permit(for: core.generation) else { return }
    guard store.change({ $0.appleAdReports = .called }) else {
      // The next launch would call again. So nobody calls now, and that launch does.
      core.finished(permit)
      store.change { $0.appleAdReports = .open }
      return
    }
    isCalling = true
    core.start { line in
      // Of this and a no at the same moment, exactly one wins.
      let answer = await line.seams.device.startAdReports { permit.begin(withdraw: {}) }
      await line.run {
        $0.core.finished(permit)
        $0.core.registrar?.appleAdReports.called(answer)
      }
    }
  }

  /// This counts after a no too.
  private func called(_ answer: AdReportsAnswer) {
    isCalling = false
    switch answer {
    case .registered: end(.registered)
    case .tooOld: end(.iosTooOld)
    case .failed(let error): end(.failed, error: error)
    case .notCalled:
      // A no came first. When a yes followed, that yes is still waiting.
      store.change { $0.appleAdReports = .open }
      decide()
    }
    for answer in waiting { answer.give(()) }
    waiting = []
  }
}

extension AppleAdReports {
  /// The words are the server's.
  enum Outcome: String, Sendable, CaseIterable {
    case registered
    /// iOS was called and answered with an error. It can be one that says nothing, also where Apple
    /// still counts the call, so this does not prove that no reports come.
    case failed
    /// iOS 15.0 to 15.3.
    case iosTooOld = "ios_too_old"
    /// The app or the account does not want it.
    case off
    /// The Info.plist asks for no copies.
    case noEndpoint = "no_endpoint"
    /// The app was on this phone before it had this SDK, or that is in doubt.
    case notNew = "not_new"
    /// The install is older than Apple's time for the first value.
    case tooLate = "too_late"
    // Another SDK in the app does it.
    case leftToAdjust = "left_to_adjust"
    case leftToAppsFlyer = "left_to_appsflyer"
    case leftToSingular = "left_to_singular"
    case leftToBranch = "left_to_branch"
    case leftToKochava = "left_to_kochava"
    case leftToTenjin = "left_to_tenjin"
    case leftToFirebase = "left_to_firebase"
    case leftToMeta = "left_to_meta"
    case leftToTikTok = "left_to_tiktok"
    /// One of the smaller ones.
    case leftToOther = "left_to_other"
  }

  /// As it is saved with the install. Nil there: the install is not new.
  enum State: Equatable, Sendable {
    /// A new install, and nothing is decided.
    case open
    /// Saved before the call. Nobody may call after that.
    case called
    /// For good, whatever changes later in the app or the dashboard.
    case done(Outcome)

    /// A word of a later version says that it is decided, and no more.
    init(saved: String) {
      self = saved == "open" ? .open : Outcome(rawValue: saved).map(State.done) ?? .called
    }

    var text: String {
      switch self {
      case .open: "open"
      case .called: "called"
      case .done(let outcome): outcome.rawValue
      }
    }
  }

  /// The file of a new install always has the date of Documents. See `InstallClassifier.isSurelyNew`.
  private var isTooLate: Bool {
    guard let state = store.current else { return false }
    return core.seams.clock.wallMs() - (state.documentsCreatedMs ?? state.createdAtMs) >= Self.maxAgeMs
  }

  private var hasEndpoint: Bool {
    Self.endpointKeys.contains { key in
      core.seams.device.infoText(key).map { !$0.allSatisfy(\.isWhitespace) } ?? false
    }
  }
}

/// An SDK that sets conversion values itself. Next to one of them this SDK stays silent: its 0
/// could replace a value that the other one has set.
struct OtherAdSDK: Sendable {
  var outcome: AppleAdReports.Outcome
  /// Any of these classes says that the SDK is in the app. One of Swift has the name of its module
  /// in front.
  var classes: [String]
  /// The key in the app's Info.plist that turns this off in the other SDK, with false.
  var offSwitch: String?
  /// Meta's SDK alone looks for its key in the UserDefaults first, so a true there goes before it.
  var isSavedToo = false

  /// The first one that is there is named, so those that are sure to register come first. The
  /// names are from the source or the binary of each SDK, as published in December 2026.
  static let all = [
    // The first one only from version 4.33.
    OtherAdSDK(outcome: .leftToAdjust, classes: ["ADJSKAdNetwork", "ADJConfig"]),
    // The second one is its small client that does nothing else.
    OtherAdSDK(outcome: .leftToAppsFlyer, classes: ["AppsFlyerLib", "AFSDKLessClient"]),
    OtherAdSDK(outcome: .leftToSingular, classes: ["Singular"]),
    // Not `Branch`, which can be a class of any app.
    OtherAdSDK(outcome: .leftToBranch, classes: ["BNCSKAdNetwork"]),
    // The second one before version 8.
    OtherAdSDK(outcome: .leftToKochava, classes: ["KVAMeasurement", "KVATracker"]),
    OtherAdSDK(outcome: .leftToTenjin, classes: ["TenjinSDK"]),
    // The second one is GoogleAppMeasurement, which also comes without Firebase.
    OtherAdSDK(
      outcome: .leftToFirebase, classes: ["FIRAnalytics", "APMAnalytics"],
      offSwitch: "GOOGLE_ANALYTICS_REGISTRATION_WITH_AD_NETWORK_ENABLED"),
    OtherAdSDK(
      outcome: .leftToMeta, classes: ["FBSDKAppEvents"], offSwitch: "FacebookSKAdNetworkReportEnabled",
      isSavedToo: true),
    OtherAdSDK(outcome: .leftToTikTok, classes: ["TikTokBusiness"]),
    OtherAdSDK(
      outcome: .leftToOther,
      classes: [
        // Airbridge, and before version 4.
        "Airbridge.Airbridge", "AirBridge",
        // AppMetrica, and before version 5.
        "AMASKAdNetworkRequestor", "YMMSKAdNetworkRequestor",
        // Affise, justtrack, SolarEngine, AdTrace, Snap App Ads Kit, Freshpaint.
        "AffiseStoreKitWrapper", "JustTrackSDK.JustTrackSdkImpl", "SESKAdNetwork", "ADTSKAdNetwork", "SAAKAppAdsKit",
        "FPAnalytics",
        // Linkrunner, and inside its package for React Native.
        "LinkrunnerKit.LinkrunnerSDK", "LinkrunnerRNBridge",
        // @brigad/react-native-skadnetwork, react-native-skadnetwork and expo-skadnetwork.
        "RNSKAdNetwork", "SKAdNetworkModule", "ExpoSkadnetworkModule.ExpoSkadnetworkModule",
      ]),
  ]

  static func inApp(_ device: any DeviceAccess) -> OtherAdSDK? {
    all.first { sdk in
      sdk.classes.contains(where: device.hasClass) && !sdk.isTurnedOff(device)
    }
  }

  private func isTurnedOff(_ device: any DeviceAccess) -> Bool {
    guard let offSwitch else { return false }
    return device.infoSwitch(offSwitch) == false && !(isSavedToo && device.savedSwitch(offSwitch) == true)
  }
}
