import Foundation

/// One answer from a call that may take long or never end. The first one
/// counts: from the work, from a time limit or from a cancelled task.
final class Answer<Value: Sendable>: Sendable {
  private enum State {
    case open
    case waiting(CheckedContinuation<Value?, Never>)
    case given(Value?)
  }

  private let state = Locked(State.open)

  var isGiven: Bool {
    state.withLock { if case .given = $0 { true } else { false } }
  }

  /// - Returns: whether this is the one that counts. False when somebody was
  ///   faster, such as a caller that was cancelled.
  @discardableResult
  func give(_ value: Value?) -> Bool {
    let (isFirst, waiter): (Bool, CheckedContinuation<Value?, Never>?) = state.withLock { state in
      switch state {
      case .open:
        state = .given(value)
        return (true, nil)
      case .waiting(let waiter):
        state = .given(value)
        return (true, waiter)
      case .given:
        return (false, nil)
      }
    }
    waiter?.resume(returning: value)
    return isFirst
  }

  /// Waits for the answer. For one caller only.
  func value() async -> Value? {
    await withCheckedContinuation { wait(with: $0) }
  }

  fileprivate func wait(with waiter: CheckedContinuation<Value?, Never>) {
    let early: Value?? = state.withLock { state in
      if case .given(let value) = state { return .some(value) }
      state = .waiting(waiter)
      return .none
    }
    if let early { waiter.resume(returning: early) }
  }
}

/// Starts something that answers later, and waits for the first answer. Nil as
/// soon as the task is cancelled; `start` is not called when it already was.
func firstAnswer<Value: Sendable>(_ start: (Answer<Value>) -> Void) async -> Value? {
  let answer = Answer<Value>()
  return await withTaskCancellationHandler {
    await withCheckedContinuation { waiter in
      answer.wait(with: waiter)
      if !answer.isGiven { start(answer) }
    }
  } onCancel: {
    answer.give(nil)
  }
}

/// Runs a blocking read on a background thread that is not one of Swift's own:
/// those are few, and a read can hold its thread for minutes.
///
/// - Parameter queue: a serial queue for reads that must not run side by side.
func offMain<Value: Sendable>(
  on queue: DispatchQueue = .global(qos: .userInitiated),
  _ read: @escaping @Sendable () -> Value?
) async -> Value? {
  await firstAnswer { answer in
    queue.async {
      // Cancelled while it waited for a thread: don't ask the phone, since the
      // pasteboard would ask the user.
      guard !answer.isGiven else { return }
      answer.give(read())
    }
  }
}

/// Runs a read that UIKit allows only on the main thread. When that thread is
/// busy, only the caller waits.
func onMain<Value: Sendable>(_ read: @escaping @MainActor @Sendable () -> Value?) async -> Value? {
  await firstAnswer { answer in
    Task { @MainActor in
      guard !answer.isGiven else { return }
      answer.give(read())
    }
  }
}

/// A value behind a lock. `OSAllocatedUnfairLock` needs iOS 16 and `Mutex`
/// iOS 18.
final class Locked<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ value: Value) {
    self.value = value
  }

  func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
    lock.lock()
    defer { lock.unlock() }
    return body(&value)
  }
}
