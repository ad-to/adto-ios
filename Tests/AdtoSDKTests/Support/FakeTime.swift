import Foundation

@testable import AdtoSDK

/// Time that stands still until the test moves it: the phone's clock, the time
/// since the phone started, and the timers. It belongs to the phone, so it
/// stays when the app is closed.
final class FakeTime: Clock, Scheduler {
  private struct State {
    var wallMs: Int64 = 1_798_200_000_000  // 2026-12-25T12:00:00Z
    var monoMs: Int64 = 5_000_000
    var offsetMin = 120
    var lastTimer = 0
    var timers: [Timer] = []

    mutating func pass(_ ms: Int64) {
      wallMs += ms
      monoMs += ms
    }
  }

  private struct Timer {
    var id: Int
    var dueMs: Int64
    var fire: @Sendable () -> Void
  }

  private struct Handle: Cancellable {
    let cancelTimer: @Sendable () -> Void
    func cancel() { cancelTimer() }
  }

  private let state = Locked(State())

  func wallMs() -> Int64 { state.withLock { $0.wallMs } }
  func monoMs() -> Int64 { state.withLock { $0.monoMs } }
  func utcOffsetMin() -> Int { state.withLock { $0.offsetMin } }

  func after(_ delayMs: Int64, _ fire: @escaping @Sendable () -> Void) -> any Cancellable {
    let id = state.withLock { state in
      state.lastTimer += 1
      state.timers.append(Timer(id: state.lastTimer, dueMs: state.monoMs + max(0, delayMs), fire: fire))
      return state.lastTimer
    }
    return Handle { [weak self] in self?.state.withLock { $0.timers.removeAll { $0.id == id } } }
  }

  /// How long each timer still has to run, the next one first.
  var timersMs: [Int64] {
    state.withLock { state in state.timers.map { $0.dueMs - state.monoMs }.sorted() }
  }

  /// The user sets the phone's clock. Timers don't notice.
  func moveWallClock(byMs ms: Int64) {
    state.withLock { $0.wallMs += ms }
  }

  /// Moves time to the next timer that is due within `limitMs`, and takes it.
  /// Nil when there is none; then all of `limitMs` has passed.
  private func next(within limitMs: Int64) -> (passedMs: Int64, fire: @Sendable () -> Void)? {
    state.withLock { state in
      // Of two timers for the same moment, the one that was set first.
      let next = state.timers.enumerated().min { ($0.element.dueMs, $0.offset) < ($1.element.dueMs, $1.offset) }
      let passed = max(0, (next?.element.dueMs ?? .max) - state.monoMs)
      guard let next, passed <= limitMs else {
        state.pass(limitMs)
        return nil
      }
      state.timers.remove(at: next.offset)
      state.pass(passed)
      return (passed, next.element.fire)
    }
  }

  /// Fires the next timer at once, for a test of what happens while something
  /// else runs. False when none is due by then.
  func fireDue(within ms: Int64) -> Bool {
    guard let (_, fire) = next(within: ms) else { return false }
    fire()
    return true
  }

  /// Lets time pass, timer by timer. After each one everything it started comes
  /// to rest before the next.
  func advance(_ ms: Int64, settle: () async -> Void) async {
    await settle()
    var left = ms
    while let (passed, fire) = next(within: left) {
      left -= passed
      fire()
      await settle()
    }
  }
}
