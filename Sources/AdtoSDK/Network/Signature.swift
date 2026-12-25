import CryptoKit
import Foundation

/// The signature of a request. The server makes the same one from the key in
/// `Authorization` and refuses the request when they differ.
///
///     x-adto-timestamp: <seconds since 1970>
///     x-adto-signature: v1=<HMAC-SHA256(key, "<timestamp>.<SHA-256 of the body>")>
///
/// Both hashes are in lower-case hex. A request without a body signs the empty
/// text.
enum Signature {
  /// - Parameter timeMs: the time on the server's clock, see `ServerClock`.
  static func headers(apiKey: String, body: Data?, timeMs: Int64) -> [(name: String, value: String)] {
    let timestamp = String(timeMs / 1000)
    let message = "\(timestamp).\(hex(SHA256.hash(data: body ?? Data())))"
    let code = HMAC<SHA256>.authenticationCode(
      for: Data(message.utf8), using: SymmetricKey(data: Data(apiKey.utf8)))
    return [("x-adto-timestamp", timestamp), ("x-adto-signature", "v1=\(hex(code))")]
  }

  private static func hex(_ bytes: some Sequence<UInt8>) -> String {
    let digits = Array("0123456789abcdef")
    return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] })
  }
}
