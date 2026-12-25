import Foundation

/// What the app gets to read when no answer came. Apps send these texts to
/// their crash reports, and the system's own ones can hold the address with the
/// device id in it, and are in the user's language. So a text is made from the
/// number of the error alone.
extension TransportException {
  init(_ error: any Error) {
    let error = error as NSError
    guard error.domain == NSURLErrorDomain else {
      self.init(kind: .connection, text: "\(error.domain) \(error.code)")
      return
    }
    let (kind, text) = Self.meaning(of: URLError.Code(rawValue: error.code))
    self.init(kind: kind, text: "\(text) (NSURLErrorDomain \(error.code))")
  }

  private static func meaning(of code: URLError.Code) -> (TransportFailure, String) {
    switch code {
    case .timedOut:
      (.timeout, "timed out")
    case .cannotFindHost, .dnsLookupFailed:
      (.dns, "the host was not found")
    case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
      .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
      .clientCertificateRequired:
      (.tls, "no secure connection")
    case .appTransportSecurityRequiresSecureConnection:
      (.tls, "App Transport Security does not allow http")
    case .notConnectedToInternet:
      (.connection, "no internet connection")
    case .cannotConnectToHost:
      (.connection, "the host did not accept the connection")
    case .networkConnectionLost:
      (.connection, "the connection was lost")
    case .cancelled:
      (.connection, "cancelled")
    default:
      (.connection, "the connection failed")
    }
  }

  static let timedOut = TransportException(kind: .timeout, text: "timed out")
  static let cancelled = TransportException(kind: .connection, text: "cancelled")
}
