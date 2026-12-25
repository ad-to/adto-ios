/// How iOS started this process. It can do so without a user: for a push, for
/// background work, or to prepare an app it expects to be opened soon.
struct LaunchInfo: Equatable, Sendable {
  enum AppState: Sendable {
    case active
    case inactive
    case background
  }

  /// Nil when UIKit has no app object yet, as in `init()` of a SwiftUI `App`.
  var appState: AppState?

  /// iOS prepared the app before anybody opened it.
  var isPrewarmed: Bool

  /// Whether files with complete protection can be read (the phone is
  /// unlocked). Nil when UIKit has no app object yet.
  var isProtectedDataAvailable: Bool?
}

extension LaunchInfo {
  /// - Parameter environment: the environment of the process. iOS puts
  ///   `ActivePrewarm` there and removes it when launching has finished.
  static func isPrewarmed(environment: [String: String]) -> Bool {
    environment["ActivePrewarm"] == "1"
  }
}
