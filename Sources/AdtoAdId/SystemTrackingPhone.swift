#if canImport(UIKit)
import AdSupport
import AppTrackingTransparency
import UIKit
import os

/// The real phone.
struct SystemTrackingPhone: TrackingPhone {
  var status: AdtoTrackingStatus {
    switch ATTrackingManager.trackingAuthorizationStatus {
    case .notDetermined: .notDetermined
    case .restricted: .restricted
    case .denied: .denied
    case .authorized: .authorized
    @unknown default: .notSupported
    }
  }

  var advertisingID: String { ASIdentifierManager.shared().advertisingIdentifier.uuidString }

  var hasUsageText: Bool {
    let text = Bundle.main.object(forInfoDictionaryKey: "NSUserTrackingUsageDescription") as? String
    return text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
  }

  @MainActor
  func untilActive() async {
    await waitUntilActive(UIApplication.didBecomeActiveNotification) { Self.isActive }
  }

  @MainActor
  func ask() async {
    _ = await ATTrackingManager.requestTrackingAuthorization()
  }

  func warn(_ text: String) {
    Logger(subsystem: "app.adto.sdk", category: "AdTo").warning("\(text, privacy: .public)")
  }

  /// By name, because `UIApplication.shared` is nil before UIKit has started, although it says
  /// that it never is.
  @MainActor
  static var isActive: Bool {
    let app = UIApplication.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue()
    return (app as? UIApplication)?.applicationState == .active
  }
}
#endif
