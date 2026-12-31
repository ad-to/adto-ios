import AdtoSDK

/// Whether the user allows tracking, as App Tracking Transparency says it.
public enum AdtoTrackingStatus: Sendable {
  /// The user was not asked yet.
  case notDetermined
  /// The phone does not allow the question, for example under parental controls.
  case restricted
  /// The user said no, or turned the question off for all apps.
  case denied
  /// The user said yes. Only then there is an advertising id.
  case authorized
  /// A status that this version of the SDK does not know.
  case notSupported
}

#if canImport(UIKit)
/// The advertising id (IDFA) for AdtoSDK, and Apple's question that it needs.
///
/// ```swift
/// var config = AdtoConfig(apiKey: "adto_pub_…", enabled: false)
/// config.advertisingIdProvider = AdtoAdId.provider
/// Adto.shared.initialize(config)
///
/// Task { await startCollection() }
///
/// /// Asks Apple's question, then turns collection on. Only until that worked once: after it the
/// /// SDK's saved answer counts, so a later `setEnabled(false)` of your own stays a no.
/// func startCollection() async {
///   let key = "adtoCollectionStarted"
///   guard !UserDefaults.standard.bool(forKey: key) else { return }
///   await AdtoAdId.requestTracking()
///   do {
///     try await Adto.shared.setEnabled(true)
///     UserDefaults.standard.set(true, forKey: key)
///   } catch {
///     // Not saved. The next launch tries again.
///   }
/// }
/// ```
///
/// The id goes only with the registration of the install, so the user has to answer before
/// that. In an app with its own question about collection, call this only after a yes there.
@available(iOSApplicationExtension, unavailable)
public enum AdtoAdId {
  private static let tracking = Tracking(phone: SystemTrackingPhone())

  /// For `AdtoConfig.advertisingIdProvider`. Only reads, and never asks the user. Without
  /// the user's permission it gives no id and says that it is limited.
  public static let provider: AdtoAdvertisingIdProvider = { tracking.advertisingID() }

  /// What the user has answered. Asks nothing.
  public static func trackingStatus() -> AdtoTrackingStatus {
    tracking.phone.status
  }

  /// Shows Apple's question when the user has not answered it yet, and returns the answer.
  /// iOS shows it once for each install of the app; later calls only return the status.
  ///
  /// Your Info.plist needs `NSUserTrackingUsageDescription`. Without that text iOS would end
  /// the app, so this then asks nothing, logs a warning and returns `notDetermined`.
  ///
  /// iOS shows the question only while the app is active. A call that comes earlier, such as
  /// one from the start of the app, waits for that. So it does not return in a process that
  /// never shows a screen, unless the caller's task is cancelled; then nobody is asked.
  /// `notDetermined` says that the user has not answered: call this again later. Of two calls at
  /// once only one asks, and both get the answer.
  @discardableResult
  public static func requestTracking() async -> AdtoTrackingStatus {
    await tracking.request()
  }
}
#endif
