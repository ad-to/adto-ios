import Foundation

@testable import AdtoSDK

/// A place where a fake stops until the test lets it go on.
final class Hold: Sendable {
  private struct State {
    var isOpen = false
    var waiting: [Answer<Void>] = []
  }

  private let state = Locked(State())

  /// How many wait here now.
  var waiting: Int { state.withLock { $0.waiting.filter { !$0.isGiven }.count } }

  /// Everyone who waits goes on, and nobody has to wait any more.
  func release() {
    let waiting = state.withLock { state in
      state.isOpen = true
      defer { state.waiting = [] }
      return state.waiting
    }
    for answer in waiting { answer.give(()) }
  }

  /// Also ends when the task is cancelled.
  func wait() async {
    _ = await firstAnswer { add($0) }
  }

  /// Gives the answer at `release`, for someone who also waits for other things.
  func add(_ answer: Answer<Void>) {
    let isOpen = state.withLock { state in
      if !state.isOpen { state.waiting.append(answer) }
      return state.isOpen
    }
    if isOpen { answer.give(()) }
  }
}
