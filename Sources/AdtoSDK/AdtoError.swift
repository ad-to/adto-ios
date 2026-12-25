import Foundation

/// Why a call failed.
public struct AdtoError: Error, Sendable, Equatable {
  /// Not an enum, because a later version can have more of them: a `switch` over
  /// it needs a `default`.
  public struct Kind: Sendable, Hashable, CustomStringConvertible {
    let name: String

    public var description: String { name }

    /// The server refused the call. `statusCode` and usually `code` say more.
    public static let api = Kind(name: "api")
    /// No answer from the server.
    public static let network = Kind(name: "network")
    /// The SDK was used or set up wrongly, could not save a choice, or was given a link
    /// whose data is too large or nested too deep.
    public static let configuration = Kind(name: "configuration")
    /// A link could not be read.
    public static let linkResolution = Kind(name: "linkResolution")
    /// Something else, such as an answer of the server that this version of the
    /// SDK can't read.
    public static let unknown = Kind(name: "unknown")
  }

  public let type: Kind
  /// In English, for developers. It holds no URL and no id.
  public let message: String
  /// The HTTP status of the server's answer. Nil when there was none.
  public let statusCode: Int?
  /// The server's reason in one word, such as `conflict` or `rate_limited`.
  public let code: String?
  /// Quote it when you report a problem: it finds the request at AdTo.
  public let requestId: String?
  /// Everything else the server said, and `retry_after_ms` when it asked to wait.
  public let details: [String: AdtoValue]

  init(
    type: Kind, message: String, statusCode: Int? = nil, code: String? = nil, requestId: String? = nil,
    details: [String: AdtoValue] = [:]
  ) {
    self.type = type
    self.message = message
    self.statusCode = statusCode
    self.code = code
    self.requestId = requestId
    self.details = details
  }
}

extension AdtoError: LocalizedError {
  /// `message`, so that `localizedDescription` says what happened.
  public var errorDescription: String? { message }
}

extension AdtoError {
  static func network(_ message: String) -> AdtoError {
    AdtoError(type: .network, message: message)
  }

  static func configuration(_ message: String) -> AdtoError {
    AdtoError(type: .configuration, message: message)
  }

  static func linkResolution(_ message: String) -> AdtoError {
    AdtoError(type: .linkResolution, message: message)
  }

  static func unknown(_ message: String) -> AdtoError {
    AdtoError(type: .unknown, message: message)
  }
}
