import Foundation

@testable import AdtoSDK

/// A server on this machine that lets nobody in until `open`: a phone on a slow
/// network waits like this for its connection. The system answers a new
/// connection only while the queue of the socket has room, and here that queue is
/// full from the start.
final class LateServer: Sendable {
  private let socket: Int32
  private let filler: Int32
  let port: UInt16
  private let seen = Locked([String]())

  /// The first line of each request that arrived, such as "GET /a HTTP/1.1".
  var requests: [String] { seen.withLock { $0 } }
  var url: String { "http://127.0.0.1:\(port)" }

  init() throws {
    socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    filler = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let (server, client) = (socket, filler)
    let isFull = withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
        bind(server, address, length) == 0 && listen(server, 1) == 0 && getsockname(server, address, &length) == 0
          && connect(client, address, length) == 0
      }
    }
    port = UInt16(bigEndian: address.sin_port)
    guard isFull else { throw POSIXError(.EADDRNOTAVAIL) }
  }

  deinit {
    close(filler)
    close(socket)
  }

  /// Lets everybody in, one after the other, and answers each request with 200.
  func open() {
    Thread.detachNewThread { [self] in
      while true {
        // Ends the thread when nobody came for a while.
        var waiting = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
        guard poll(&waiting, 1, 5_000) == 1 else { return }
        let connection = accept(socket, nil, nil)
        defer { close(connection) }
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var readable = pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
        var bytes = [UInt8](repeating: 0, count: 4_096)
        guard poll(&readable, 1, 200) == 1, case let count = read(connection, &bytes, bytes.count), count > 0 else {
          continue
        }
        let line = String(decoding: bytes[..<count], as: UTF8.self).components(separatedBy: "\r\n")[0]
        seen.withLock { $0.append(line) }
        let answer = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        _ = answer.withCString { write(connection, $0, strlen($0)) }
      }
    }
  }
}
