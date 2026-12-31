import Foundation

/// Waits until the app is active. Also ends when the task is cancelled.
///
/// - Parameters:
///   - becameActive: what iOS reports then, in `center`.
///   - isActive: whether it is active now. Asked again after each report, because the app can have
///     become inactive in between, for example for another question of iOS.
@MainActor
func waitUntilActive(
  _ becameActive: Notification.Name, in center: NotificationCenter = .default, isActive: @MainActor () -> Bool
) async {
  let (reports, report) = AsyncStream.makeStream(of: Void.self)
  // Before the first look at the app, so that no report is missed in between.
  let observer = center.addObserver(forName: becameActive, object: nil, queue: nil) { _ in report.yield() }
  defer { center.removeObserver(observer) }
  if isActive() { return }
  for await _ in reports where isActive() { return }
}
