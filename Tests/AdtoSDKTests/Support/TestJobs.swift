import Foundation
import XCTest

@testable import AdtoSDK

/// Runs the line and every job of a test one after the other on one thread, in
/// the order in which they became ready. So a test runs the same way each time,
/// and `settle` is exact: when nothing is ready, everything that is left waits
/// for the test, for an answer it holds or for time it has not let pass.
///
/// This works because Swift lets a task choose where it runs, and everything it
/// calls runs there too: actors, child tasks and plain `async` functions. Only
/// a new `Task {}` does not, so the SDK starts jobs through `JobRunner` alone.
final class TestJobs: JobRunner {
  private let queue: any ReadyQueue

  init() {
    guard #available(macOS 15, iOS 18, *) else { fatalError("These tests need macOS 15 or iOS 18") }
    queue = OneThread()
  }

  func start(_ job: @escaping Job<Void>) {
    queue.start(job)
  }

  /// Waits until nothing is ready to run.
  func settle() async {
    await queue.settle()
  }

  /// Lets nothing run until `resume`. What becomes ready waits in order.
  func pause() { queue.setPaused(true) }
  func resume() { queue.setPaused(false) }

  /// While paused: runs what became ready first. False when nothing is ready.
  func step() -> Bool { queue.step() }

  /// Runs `action` once, when something becomes ready next: on the thread that
  /// made it ready, and before that thread goes on.
  func onNextReady(_ action: @escaping @Sendable () -> Void) { queue.onNextReady(action) }
}

private protocol ReadyQueue: Sendable {
  func start(_ job: @escaping Job<Void>)
  func settle() async
  func setPaused(_ isPaused: Bool)
  func step() -> Bool
  func onNextReady(_ action: @escaping @Sendable () -> Void)
}

@available(macOS 15, iOS 18, *)
private final class OneThread: TaskExecutor, ReadyQueue {
  private struct State {
    var ready: [UnownedJob] = []
    var isRunning = false
    var isPaused = false
    var waiting: [CheckedContinuation<Void, Never>] = []
    var onNextReady: (@Sendable () -> Void)?

    /// True when the caller must start the thread.
    mutating func wantsThread() -> Bool {
      guard !isRunning, !isPaused, !ready.isEmpty else { return false }
      isRunning = true
      return true
    }
  }

  private let state = Locked(State())
  private let thread = DispatchQueue(label: "app.adto.sdk.tests")

  func start(_ job: @escaping Job<Void>) {
    Task(executorPreference: self) { await job() }
  }

  func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    let (begin, action) = state.withLock { state in
      state.ready.append(job)
      defer { state.onNextReady = nil }
      return (state.wantsThread(), state.onNextReady)
    }
    action?()
    if begin { thread.async { self.runAll() } }
  }

  private func runAll() {
    while true {
      let next: UnownedJob?
      let done: [CheckedContinuation<Void, Never>]
      (next, done) = state.withLock { state in
        if !state.isPaused, !state.ready.isEmpty { return (state.ready.removeFirst(), []) }
        state.isRunning = false
        guard state.ready.isEmpty else { return (nil, []) }
        defer { state.waiting = [] }
        return (nil, state.waiting)
      }
      guard let next else {
        for waiter in done { waiter.resume() }
        return
      }
      next.runSynchronously(on: asUnownedTaskExecutor())
    }
  }

  func settle() async {
    await withCheckedContinuation { waiter in
      let isDone = state.withLock { state in
        precondition(!state.isPaused, "settle would wait forever: call resume first")
        if state.ready.isEmpty, !state.isRunning { return true }
        state.waiting.append(waiter)
        return false
      }
      if isDone { waiter.resume() }
    }
  }

  func onNextReady(_ action: @escaping @Sendable () -> Void) {
    state.withLock { $0.onNextReady = action }
  }

  func setPaused(_ isPaused: Bool) {
    let begin = state.withLock { state in
      state.isPaused = isPaused
      return state.wantsThread()
    }
    if begin { thread.async { self.runAll() } }
    // What is running now ends before the test goes on.
    if isPaused { thread.sync {} }
  }

  func step() -> Bool {
    thread.sync {
      let next = state.withLock { $0.ready.isEmpty ? nil : $0.ready.removeFirst() }
      next?.runSynchronously(on: asUnownedTaskExecutor())
      return next != nil
    }
  }
}
