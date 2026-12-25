import Foundation

/// Why a try to register the install failed. The next try tells the server, as one
/// short word and never as the text of an error.
enum InstallFailure: Equatable, Sendable {
  case transport(TransportFailure)
  /// Consent ended it, or the app was closed before it had an answer.
  case interrupted
  /// The server's refusal, with its error code when that is a plain word.
  case http(Int, code: String?)
  case other

  var text: String {
    switch self {
    case .transport(.timeout): "timeout"
    case .transport(.dns): "dns"
    case .transport(.tls): "tls"
    case .transport(.connection): "connection"
    case .interrupted: "interrupted"
    case .http(let status, let code?): "http_\(status):\(code)"
    case .http(let status, nil): "http_\(status)"
    case .other: "other"
    }
  }

  static func http(_ status: Int, serverCode: String?) -> InstallFailure {
    .http(status, code: serverCode.flatMap { matches($0, "[a-z0-9_.-]{1,40}") ? $0 : nil })
  }

  /// The same request can work in a second.
  var isWorthASecondRequest: Bool {
    switch self {
    case .transport: true
    case .http(let status, _): RetryPolicy.install(status: status) == .retryNow
    case .interrupted, .other: false
    }
  }

  /// The same request can work in a minute. What the server would only refuse again
  /// waits for the next launch.
  var isTransient: Bool {
    switch self {
    case .transport, .interrupted: true
    case .http(let status, _): !(400..<500).contains(status) || status == 408 || status == 429
    case .other: false
    }
  }

  /// A connection that works again can fix it. A server that answered keeps its
  /// wait, or every phone would ask a failing server at once.
  var isFixedByAConnection: Bool {
    switch self {
    case .transport, .interrupted: true
    case .http, .other: false
    }
  }
}

// MARK: - From the file

extension InstallFailure {
  /// A reason as it was saved. Older versions of the Flutter SDK saved the text of
  /// the error instead. Nil when nothing was saved.
  init?(saved text: String?) {
    guard let text, !text.isEmpty else { return nil }
    let words: [InstallFailure] = [
      .transport(.timeout), .transport(.dns), .transport(.tls), .transport(.connection), .interrupted, .other,
    ]
    if let word = words.first(where: { $0.text == text }) {
      self = word
    } else if Self.matches(text, "http_[0-9]{3}(:[a-z0-9_.-]{1,40})?"), let status = Int(text.dropFirst(5).prefix(3)) {
      self = .http(status, serverCode: String(text.dropFirst(9)))
    } else if let refusal = Self.refusal(in: text) {
      self = refusal
    } else {
      self = Self.words(in: text)
    }
  }

  /// Such as "(Status: 401, stale_timestamp)".
  private static func refusal(in text: String) -> InstallFailure? {
    guard let range = text.range(of: #"\(Status: [0-9]{3}(, [^)\s]+)?\)"#, options: .regularExpression) else {
      return nil
    }
    let parts = text[range].dropFirst("(Status: ".count).dropLast().components(separatedBy: ", ")
    return Int(parts[0]).map { .http($0, serverCode: parts.count > 1 ? parts[1] : nil) }
  }

  private static func words(in text: String) -> InstallFailure {
    let kinds: [(InstallFailure, [String])] = [
      (.transport(.timeout), ["timed out", "TimeoutException"]),
      (
        .transport(.dns),
        ["Failed host lookup", "No address associated with hostname", "nodename nor servname"]
      ),
      (
        .transport(.tls),
        ["HandshakeException", "TlsException", "CertificateException", "CERTIFICATE_VERIFY_FAILED"]
      ),
      (.transport(.connection), ["SocketException", "ClientException", "HttpException", "Network error"]),
    ]
    return kinds.first { $0.1.contains { text.contains($0) } }?.0 ?? .other
  }

  /// The whole text.
  private static func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: .regularExpression) == text.startIndex..<text.endIndex
  }
}
