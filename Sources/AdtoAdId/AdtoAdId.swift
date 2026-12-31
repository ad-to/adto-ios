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
/// // Once your app has a screen:
/// await AdtoAdId.requestTracking()
/// try await Adto.shared.setEnabled(true)
/// ```
///
/// The id goes only with the registration of the install, so the user has to answer before
/// that.
@available(iOSApplicationExtension, unavailable)
public enum AdtoAdId {
  private static let tracking = Tracking(phone: SystemTrackingPhone())

  /// For `AdtoConfig.advertisingIdProvider`. Only reads, and never asks the user. Without
  /// the user's permission it gives no id and says that it is limited.
  public static let provider: AdvertisingIdProvider = { tracking.advertisingID() }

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
  /// `notDetermined` says that the user has not answered: call this again later.
  @discardableResult
  public static func requestTracking() async -> AdtoTrackingStatus {
    await tracking.request()
  }
}
#endif
