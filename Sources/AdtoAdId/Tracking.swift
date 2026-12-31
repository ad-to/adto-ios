import AdtoSDK

/// What the phone knows about tracking. A protocol, so that tests can use a fake phone.
protocol TrackingPhone: Sendable {
  var status: AdtoTrackingStatus { get }
  /// Zeros without the permission.
  var advertisingID: String { get }
  /// Whether Info.plist says why the app asks. Without it the question ends the app.
  var hasUsageText: Bool { get }

  /// Returns once the user sees the app, or when the task is cancelled.
  func untilActive() async
  /// Shows the question. Returns when iOS has an answer or shows nothing.
  func ask() async
  func warn(_ text: String)
}

/// When the id is given, and when the user is asked.
struct Tracking: Sendable {
  private static let zeros = "00000000-0000-0000-0000-000000000000"

  let phone: any TrackingPhone

  func advertisingID() -> AdtoAdvertisingId {
    guard phone.status == .authorized else { return AdtoAdvertisingId(limited: true) }
    let id = phone.advertisingID
    // Also with the permission, for example on the simulator.
    guard !id.isEmpty, id != Self.zeros else { return AdtoAdvertisingId(limited: true) }
    return AdtoAdvertisingId(id: id)
  }

  func request() async -> AdtoTrackingStatus {
    guard phone.status == .notDetermined else { return phone.status }
    guard phone.hasUsageText else {
      phone.warn("The user was not asked about tracking: NSUserTrackingUsageDescription is not in Info.plist.")
      return .notDetermined
    }
    await phone.untilActive()
    // Another call may have asked during the wait.
    if !Task.isCancelled, phone.status == .notDetermined { await phone.ask() }
    // Not what iOS answers to the question: that can be a no when it was not shown at all.
    return phone.status
  }
}
