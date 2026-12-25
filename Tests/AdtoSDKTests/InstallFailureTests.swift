import XCTest

@testable import AdtoSDK

/// Why a try failed, as the next one reports it. The server takes only
/// `[a-z0-9_:.-]{1,64}`.
final class InstallFailureTests: XCTestCase {
  func testEveryFailureIsOneWord() {
    let all: [(InstallFailure, String)] = [
      (.transport(.timeout), "timeout"), (.transport(.dns), "dns"), (.transport(.tls), "tls"),
      (.transport(.connection), "connection"), (.interrupted, "interrupted"), (.other, "other"),
      (.http(503, serverCode: nil), "http_503"),
      (.http(401, serverCode: "stale_timestamp"), "http_401:stale_timestamp"),
    ]
    for (failure, text) in all {
      XCTAssertEqual(failure.text, text)
      XCTAssertEqual(InstallFailure(saved: text), failure, "read back")
    }
  }

  func testACodeThatIsNoPlainWordIsLeftOut() {
    for code in ["Bad Request!", "", "a b", "UPPER", "a\nb", "a\n", String(repeating: "a", count: 41)] {
      XCTAssertEqual(InstallFailure.http(400, serverCode: code).text, "http_400", code)
    }
    let longest = String(repeating: "a", count: 40)
    XCTAssertEqual(InstallFailure.http(400, serverCode: longest).text, "http_400:\(longest)")
  }

  func testTheErrorTextOfAnOlderSDKIsReadTheSameWay() {
    for (text, expected) in [
      ("AdtoError: Failed to log app install: request timed out", "timeout"),
      ("TimeoutException after 0:00:15.000000: Future not completed", "timeout"),
      (
        "AdtoError: Network error: ClientException with SocketException: Failed host lookup: 'api.adto.app' (OS Error: No address associated with hostname, errno = 7)",
        "dns"
      ),
      ("SocketException: x (OS Error: nodename nor servname provided, or not known, errno = 8)", "dns"),
      (
        "AdtoError: Network error: HandshakeException: Handshake error in client (OS Error: CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate(handshake.cc:393))",
        "tls"
      ),
      (
        "AdtoError: Network error: ClientException with SocketException: Connection refused (OS Error: Connection refused, errno = 61)",
        "connection"
      ),
      (
        "AdtoError: SDK request timestamp is stale or invalid (Status: 401, stale_timestamp) [request r1] Details: {code: stale_timestamp}",
        "http_401:stale_timestamp"
      ),
      ("AdtoError: Bad gateway (Status: 502)", "http_502"),
      ("AdtoError: no (Status: 400, Bad)", "http_400"),
      ("FormatException: bad json", "other"),
      ("http_99", "other"), ("http_503:Bad code", "other"), ("timeout\n", "other"),
    ] {
      XCTAssertEqual(InstallFailure(saved: text)?.text, expected, text)
    }
    XCTAssertNil(InstallFailure(saved: nil))
    XCTAssertNil(InstallFailure(saved: ""))
  }

  private func failure(_ text: String) throws -> InstallFailure { try XCTUnwrap(InstallFailure(saved: text)) }

  func testWhatAWorkingConnectionMayFix() throws {
    for text in ["timeout", "dns", "tls", "connection", "interrupted"] {
      XCTAssertTrue(try failure(text).isFixedByAConnection, text)
    }
    for text in ["http_503", "http_429", "http_408", "http_400", "other"] {
      XCTAssertFalse(try failure(text).isFixedByAConnection, text)
    }
  }

  func testWhatMayWorkInAMinute() throws {
    for text in [
      "timeout", "dns", "tls", "connection", "interrupted", "http_500", "http_503", "http_408", "http_429", "http_302",
    ] {
      XCTAssertTrue(try failure(text).isTransient, text)
    }
    for text in ["http_400", "http_401:stale_timestamp", "http_403", "http_413", "other"] {
      XCTAssertFalse(try failure(text).isTransient, text)
    }
  }

  func testWhatIsWorthASecondRequestAtOnce() throws {
    for text in ["timeout", "dns", "tls", "connection", "http_500", "http_503", "http_408", "http_429"] {
      XCTAssertTrue(try failure(text).isWorthASecondRequest, text)
    }
    for text in ["interrupted", "http_302", "http_400", "http_401", "other"] {
      XCTAssertFalse(try failure(text).isWorthASecondRequest, text)
    }
  }
}
