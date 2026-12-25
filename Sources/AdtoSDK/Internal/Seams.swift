import Foundation

// Everything the SDK needs from outside, as protocols. The logic knows only
// these, so a test can replace the server, the time, the disk and the phone.

// MARK: - Network

struct HttpRequest: Sendable {
  var method: String
  var url: String
  var headers: [(name: String, value: String)]
  var body: Data?
  /// For the whole call, from the start to the last byte of the answer.
  var timeoutMs: Int64
}

struct HttpResponse: Sendable {
  var status: Int
  /// Names in lower case.
  var headers: [String: String]
  var body: Data
}

/// Why no answer came. Anything that fits no other case is `connection`.
enum TransportFailure: Sendable, Equatable {
  case timeout
  case dns
  case tls
  case connection
}

/// No answer from the server. `text` never holds the URL or an id.
struct TransportException: Error, Equatable {
  var kind: TransportFailure
  var text: String
}

protocol HttpTransport: Sendable {
  /// One request in, one answer out, whatever its status is.
  ///
  /// - Returns: nil when the permit was revoked in time. Then it was not sent.
  ///   In rare cases the server has it all the same, so a second try needs the same
  ///   attempt id.
  func send(_ request: HttpRequest, permit: SendPermit?) async throws(TransportException) -> HttpResponse?
}

/// The right to start one request, given out on the line.
///
/// The line decides whether a request may go, and the request starts a moment
/// later on another thread. An opt-out can finish in between. So the transport
/// asks once more, directly before it starts, and the opt-out revokes every
/// permit: exactly one of the two wins.
///
/// A request that has begun can still wait for its connection, for seconds on a
/// slow network. So the opt-out also takes back what has not left the phone; what
/// has left counts as sent, and its answer is used.
final class SendPermit: Sendable {
  private enum State {
    case open
    case begun(withdraw: @Sendable () -> Void)
    case revoked
  }

  private let state = Locked(State.open)

  /// True once, unless the permit was revoked first.
  ///
  /// - Parameter withdraw: stops the request if nothing of it has left yet. Called
  ///   at most once, on any thread, and maybe before the request has started.
  func begin(withdraw: @escaping @Sendable () -> Void) -> Bool {
    state.withLock { state in
      guard case .open = state else { return false }
      state = .begun(withdraw: withdraw)
      return true
    }
  }

  func revoke() {
    let withdraw: (@Sendable () -> Void)? = state.withLock { state in
      defer { state = .revoked }
      if case .begun(let withdraw) = state { return withdraw }
      return nil
    }
    withdraw?()
  }

  /// Not used and not revoked.
  var isOpen: Bool {
    state.withLock { if case .open = $0 { true } else { false } }
  }
}

// MARK: - Time

protocol Clock: Sendable {
  /// The phone's clock, in milliseconds since 1970. The user can change it.
  func wallMs() -> Int64
  /// Never goes back, and also runs while the phone sleeps. For waits.
  func monoMs() -> Int64
  /// The offset of the phone's time zone now.
  func utcOffsetMin() -> Int
}

protocol Scheduler: Sendable {
  /// Calls `fire` once, later and on any thread. `fire` must do nothing but
  /// post to the line or give an answer. Use `Core.after` on the line.
  func after(_ delayMs: Int64, _ fire: @escaping @Sendable () -> Void) -> any Cancellable
}

protocol Cancellable: Sendable {
  func cancel()
}

// MARK: - Work beside the line

/// Work that waits, such as a request or a read of the phone. It holds no state
/// of the SDK and reaches it only through the line.
typealias Job<Value> = @Sendable () async -> Value

protocol JobRunner: Sendable {
  /// Starts a job and returns at once.
  func start(_ job: @escaping Job<Void>)
}

// MARK: - Log

protocol Logger: Sendable {
  /// Only with debug logging on.
  func debug(_ text: @autoclosure () -> String)
  /// Always.
  func warn(_ text: String)
  func setDebug(_ isOn: Bool)
}

// MARK: - All of them

struct Seams: Sendable {
  var clock: any Clock
  var scheduler: any Scheduler
  var jobs: any JobRunner
  var transport: any HttpTransport
  /// Only the line calls it.
  var files: any StateFiles
  var device: any DeviceAccess
  var log: any Logger
  var mark: any SDKMark = EnvironmentMark()
}

extension Seams {
  /// What a read of the phone answers, or nil when it takes longer than
  /// `limitMs`. The read itself is not stopped.
  func within<Value: Sendable>(_ limitMs: Int64, _ read: @escaping Job<Value?>) async -> Value? {
    let answer = Answer<Value>()
    let limit = scheduler.after(limitMs) { answer.give(nil) }
    jobs.start { answer.give(await read()) }
    defer { limit.cancel() }
    return await answer.value()
  }
}
