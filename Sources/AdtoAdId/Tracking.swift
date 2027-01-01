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
  let phone: any TrackingPhone
  private let question = Question()

  init(phone: any TrackingPhone) {
    self.phone = phone
  }

  func advertisingID() -> AdtoAdvertisingId {
    guard phone.status == .authorized else { return AdtoAdvertisingId(limited: true) }
    // It can be zeros with the permission too, for example on the simulator.
    return AdtoAdvertisingId(id: phone.advertisingID).sendable
  }

  func request() async -> AdtoTrackingStatus {
    guard phone.status == .notDetermined else { return phone.status }
    guard phone.hasUsageText else {
      phone.warn("The user was not asked about tracking: NSUserTrackingUsageDescription is not in Info.plist.")
      return .notDetermined
    }
    await phone.untilActive()
    if !Task.isCancelled { await question.ask(phone) }
    // Not what iOS answers to the question: that can be a no when it was not shown at all.
    return phone.status
  }
}

/// One question at a time, for an app that asks from two windows at once. The second call waits for
/// the answer to the first.
private actor Question {
  /// Belongs to no caller, so one that is cancelled takes nothing from the others.
  private var running: Task<Void, Never>?

  func ask(_ phone: any TrackingPhone) async {
    if let running { return await running.value }
    // The user may have answered another call meanwhile.
    guard phone.status == .notDetermined else { return }
    let task = Task {
      await phone.ask()
      running = nil
    }
    running = task
    await task.value
  }
}
