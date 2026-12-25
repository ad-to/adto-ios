import Foundation

/// Why a call failed.
public struct AdtoError: Error, Sendable, Equatable {
  public enum Kind: Sendable {
    /// The server refused the call. `statusCode` and usually `code` say more.
    case api
    /// No answer from the server.
    case network
    /// The SDK was used or set up wrongly, or could not save a choice.
    case configuration
    /// A link could not be read.
    case linkResolution
    case unknown
  }

  public let type: Kind
  /// In English, for developers. It holds no URL and no id.
  public let message: String
  /// The HTTP status of an `api` error.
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
