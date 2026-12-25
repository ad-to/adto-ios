import Foundation

@testable import AdtoSDK

/// iOS as it tells about the screen. Until the SDK has started it tells nobody.
final class FakeAppStarts: AppStarts {
  private let state = Locked((lines: [AdtoLine](), thread: ObjectIdentifier?.none))

  /// How often the SDK asked to be told.
  var observers: Int { state.withLock { $0.lines.count } }

  /// The thread on which it asked.
  var thread: ObjectIdentifier? { state.withLock { $0.thread } }

  func observe(_ line: AdtoLine) {
    let thread = ObjectIdentifier(Thread.current)
    state.withLock { state in
      state.lines.append(line)
      state.thread = thread
    }
  }

  /// A window becomes active.
  func sceneActive() { tell { $0.core.screenShown() } }
  func becameActive() { tell { $0.core.foreground() } }

  private func tell(_ command: @escaping AdtoLine.Command) {
    for line in state.withLock({ $0.lines }) { line.post(command) }
  }
}
