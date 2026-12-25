import Foundation
import os

/// The phone's clocks.
struct SystemClock: Clock {
  func wallMs() -> Int64 {
    IsoTime.ms(Date())
  }

  func monoMs() -> Int64 {
    Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000)
  }

  func utcOffsetMin() -> Int {
    TimeZone.current.secondsFromGMT() / 60
  }
}

struct SystemJobs: JobRunner {
  func start(_ job: @escaping Job<Void>) {
    Task.detached { await job() }
  }
}

struct SystemScheduler: Scheduler {
  func after(_ delayMs: Int64, _ fire: @escaping @Sendable () -> Void) -> any Cancellable {
    // Longer than any wait of the SDK, and short enough to count in nanoseconds.
    let delayMs = UInt64(min(max(delayMs, 0), 366 * 86_400_000))
    let task = Task.detached {
      try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
      if !Task.isCancelled { fire() }
    }
    return Timer(task: task)
  }

  private struct Timer: Cancellable {
    let task: Task<Void, Never>
    func cancel() { task.cancel() }
  }
}

/// Prints to the console of Xcode and the Console app.
final class SystemLog: Logger {
  private let isDebug = Locked(false)
  private let log = os.Logger(subsystem: "app.adto.sdk", category: "AdTo")

  func setDebug(_ isOn: Bool) {
    isDebug.withLock { $0 = isOn }
  }

  func debug(_ text: @autoclosure () -> String) {
    guard isDebug.withLock({ $0 }) else { return }
    let text = text()
    log.info("\(text, privacy: .public)")
  }

  func warn(_ text: String) {
    log.warning("\(text, privacy: .public)")
  }
}

/// Until there is a real one: no request leaves the app.
struct NoTransport: HttpTransport {
  func send(_ request: HttpRequest, permit: SendPermit?) async throws(TransportException) -> HttpResponse? {
    throw TransportException(kind: .connection, text: "This version of the AdTo SDK sends no requests")
  }
}

#if canImport(UIKit)
extension Seams {
  /// The real phone.
  static let system = Seams(
    clock: SystemClock(),
    scheduler: SystemScheduler(),
    jobs: SystemJobs(),
    transport: NoTransport(),
    files: StateDirectory.system,
    device: SystemDevice(),
    log: SystemLog()
  )
}
#endif
