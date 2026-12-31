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
    let (activations, activation) = AsyncStream.makeStream(of: Void.self)
    // Before the look at the app, so that no moment is missed in between.
    let observer = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil
    ) { _ in activation.yield() }
    defer { NotificationCenter.default.removeObserver(observer) }
    if Self.isActive { return }
    // Also ends when the task is cancelled. The app can have become inactive again meanwhile,
    // for example for another question of iOS.
    for await _ in activations where Self.isActive { return }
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
  private static var isActive: Bool {
    let app = UIApplication.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue()
    return (app as? UIApplication)?.applicationState == .active
  }
}
#endif
