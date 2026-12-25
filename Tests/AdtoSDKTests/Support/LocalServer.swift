import Foundation
import Network

@testable import AdtoSDK

/// A small HTTP server on this machine, for the tests of the real transport. It
/// answers one request on each connection.
final class LocalServer: Sendable {
  struct Request: Sendable {
    /// Such as "GET /a?b=1".
    var line: String
    /// Names in lower case.
    var headers: [String: String]
    var body: Data
  }

  enum Reply: Sendable {
    /// The bytes as they go out. See `http`.
    case bytes(String)
    /// Takes the request and says nothing.
    case silence
    /// Answers with the other one after `release`.
    indirect case later(Hold, Reply)
    /// Starts an answer, and sends the last bytes after `release`.
    case begun(Hold, start: String, rest: String)
    /// Starts an answer and then sends one more byte again and again, so there
    /// is never a long pause and never an end.
    case drip

    static func http(_ status: String, _ headers: [String] = [], _ body: String = "") -> Reply {
      let lines = ["HTTP/1.1 \(status)", "Content-Length: \(body.utf8.count)", "Connection: close"] + headers
      return .bytes(lines.joined(separator: "\r\n") + "\r\n\r\n" + body)
    }
  }

  private struct State {
    var requests: [Request] = []
    var connections = 0
    var handshakes = 0
    var closed = 0
  }

  private let listener: NWListener
  private let queue = DispatchQueue(label: "app.adto.sdk.tests.server")
  private let state = Locked(State())
  private let holdsTLS: Bool
  private let reply: @Sendable (Request, _ number: Int) -> Reply

  /// - Parameters:
  ///   - holdsTLS: does not answer the first message of a TLS connection. So a
  ///     request to `https` is still connecting, as on a slow network.
  ///   - reply: decides on each request; the first has the number 1.
  init(holdsTLS: Bool = false, _ reply: @escaping @Sendable (Request, _ number: Int) -> Reply) async throws {
    self.holdsTLS = holdsTLS
    self.reply = reply
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
    let ready = Answer<Void>()
    listener.stateUpdateHandler = { state in
      switch state {
      case .ready: ready.give(())
      case .failed, .cancelled: ready.give(nil)
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] in self?.accept($0) }
    listener.start(queue: queue)
    guard await ready.value() != nil else { throw CocoaError(.featureUnsupported) }
  }

  deinit { listener.cancel() }

  func stop() { listener.cancel() }

  var port: UInt16 { listener.port?.rawValue ?? 0 }
  var url: String { "http://127.0.0.1:\(port)" }
  var requests: [Request] { state.withLock { $0.requests } }
  var connections: Int { state.withLock { $0.connections } }
  /// TLS connections that were begun.
  var handshakes: Int { state.withLock { $0.handshakes } }
  /// Connections that the other side has ended.
  var closed: Int { state.withLock { $0.closed } }

  private func accept(_ connection: NWConnection) {
    state.withLock { $0.connections += 1 }
    connection.start(queue: queue)
    read(connection, Data())
  }

  private func read(_ connection: NWConnection, _ old: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] new, _, isComplete, error in
      let data = old + (new ?? Data())
      // The first byte of a TLS connection. This server has none.
      if data.first == 0x16 {
        state.withLock { $0.handshakes += 1 }
        return answer(connection, holdsTLS ? .silence : .http("400 Bad Request"))
      }
      if let request = Self.parse(data) {
        let number = state.withLock { state in
          state.requests.append(request)
          return state.requests.count
        }
        answer(connection, reply(request, number))
      } else if !isComplete, error == nil {
        read(connection, data)
      } else {
        connection.cancel()
      }
    }
  }

  private func answer(_ connection: NWConnection, _ reply: Reply) {
    switch reply {
    case .bytes(let text):
      connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in connection.cancel() })
    case .silence:
      waitForTheEnd(connection)
    case .later(let hold, let reply):
      Task {
        await hold.wait()
        answer(connection, reply)
      }
    case .begun(let hold, let start, let rest):
      connection.send(content: Data(start.utf8), completion: .idempotent)
      Task {
        await hold.wait()
        answer(connection, .bytes(rest))
      }
    case .drip:
      waitForTheEnd(connection)
      connection.send(
        content: Data("HTTP/1.1 200 OK\r\nContent-Length: 100000\r\n\r\n".utf8), completion: .idempotent)
      drip(connection)
    }
  }

  private func drip(_ connection: NWConnection) {
    connection.send(
      content: Data("x".utf8),
      completion: .contentProcessed { [self] error in
        if error == nil { queue.asyncAfter(deadline: .now() + 0.02) { self.drip(connection) } }
      })
  }

  private func waitForTheEnd(_ connection: NWConnection) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [self] _, _, isComplete, error in
      guard isComplete || error != nil else { return waitForTheEnd(connection) }
      state.withLock { $0.closed += 1 }
      connection.cancel()
    }
  }

  /// Nil until all of it is there.
  private static func parse(_ data: Data) -> Request? {
    guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
    let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    let body = data[end.upperBound...]
    guard body.count >= headers["content-length"].flatMap({ Int($0) }) ?? 0 else { return nil }
    let line = lines[0].split(separator: " ").prefix(2).joined(separator: " ")
    return Request(line: line, headers: headers, body: Data(body))
  }
}
