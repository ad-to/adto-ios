import Foundation
import XCTest

@testable import AdtoSDK

final class RequestRulesTests: XCTestCase {
  // MARK: - Signature

  /// Made with Python's `hmac` and `hashlib`.
  func testSignature() {
    let cases: [(key: String, body: String?, code: String)] = [
      (
        "adto_testkey", #"{"device_id":"d1"}"#, "f8c685b82be27e17313447da11a2921e3d07cbd9225268b282b1506b9fbe8074"
      ),
      ("adto_testkey", nil, "15a52ef57b328a7e76e33ff367f99b4c933aa5223a0c4001238d682a5a2c9b00"),
      ("adto_testkey", "", "15a52ef57b328a7e76e33ff367f99b4c933aa5223a0c4001238d682a5a2c9b00"),
      ("adto_schlüssel", #"{"name":"é 🎁"}"#, "1646d7cf93e81a17fc49b171c9598be06a972b2721061384df319fc65913c161"),
    ]
    for (key, body, code) in cases {
      let headers = Signature.headers(apiKey: key, body: body.map { Data($0.utf8) }, timeMs: 1_798_200_000_999)
      XCTAssertEqual(headers.map(\.name), ["x-adto-timestamp", "x-adto-signature"])
      XCTAssertEqual(headers.map(\.value), ["1798200000", "v1=\(code)"])
    }
  }

  // MARK: - Trying again

  func testInstalls() {
    for status in [nil, 408, 429, 500, 502, 503] { XCTAssertEqual(RetryPolicy.install(status: status), .retryNow) }
    for status in [302, 400, 401, 403, 404, 413, 422] {
      XCTAssertEqual(RetryPolicy.install(status: status), .retryLater, "\(status)")
    }
    XCTAssertEqual(RetryPolicy.install(status: 200), .done)
  }

  func testEvents() {
    for status in [400, 404, 413, 422] { XCTAssertTrue(RetryPolicy.dropsEvents(status: status), "\(status)") }
    for status in [200, 302, 401, 408, 429, 500, 503] {
      XCTAssertFalse(RetryPolicy.dropsEvents(status: status), "\(status)")
    }
  }

  func testBackoff() {
    XCTAssertEqual((1...4).map { RetryPolicy.backoffMs(attempt: $0, random: 0) }, [500, 1_000, 2_000, 4_000])
    XCTAssertEqual(RetryPolicy.backoffMs(attempt: 3, random: 0.5), 3_000)
    for _ in 0..<100 { XCTAssertTrue((500..<1_001).contains(RetryPolicy.backoffMs(attempt: 1))) }
    XCTAssertEqual(RetryPolicy.backoffMs(attempt: 30, maxMs: 5_000), 5_000)
    XCTAssertEqual(RetryPolicy.backoffMs(attempt: .max), 60_000)
    XCTAssertEqual(RetryPolicy.backoffMs(attempt: -1, random: 0), 500)
  }

  func testRetryAfter() {
    let now: Int64 = 784_111_777_000  // Sun, 06 Nov 1994 08:49:37 GMT
    let cases: [String?: Int64?] = [
      "7": 7_000, " 0 ": 0, "-3": nil, "Sun, 06 Nov 1994 08:50:07 GMT": 30_000, "Sun, 06 Nov 1994 08:00:00 GMT": 0,
      nil: nil, "": nil, "soon": nil, "7.5": nil,
      // A day at most.
      "86400": 86_400_000, "86401": 86_400_000, "9223372036854775807": 86_400_000,
      "99999999999999999999": 86_400_000, "Fri, 31 Dec 9999 23:59:59 GMT": 86_400_000,
    ]
    for (header, wait) in cases {
      XCTAssertEqual(RetryPolicy.retryAfterMs(header, nowMs: now), wait, header ?? "none")
    }
  }

  func testHttpDates() {
    XCTAssertEqual(HttpDate.ms("Fri, 25 Dec 2026 12:00:00 GMT"), 1_798_200_000_000)
    XCTAssertEqual(HttpDate.ms("Thu, 01 Jan 1970 00:00:00 GMT"), 0)
    for text in [
      "", "Fri, 25 Dec 2026 12:00:00", "Fri, 25 Dec 2026 12:00:00 CET", "Fri, 32 Dec 2026 12:00:00 GMT",
      "Fr, 25 Dez 2026 12:00:00 GMT", "Friday, 25-Dec-26 12:00:00 GMT", "Fri Dec 25 12:00:00 2026",
      "Fri, 25 Dec 2026 12:00 GMT",
    ] {
      XCTAssertNil(HttpDate.ms(text), text)
    }
  }

  // MARK: - The server's clock

  private func answer(_ ms: Int64) -> [String: String] { ["date": HttpDateText.text(ms: ms), "x-request-id": "r"] }
  private let hour: Int64 = 3_600_000

  func testTheClockLearnsTheGap() {
    let time = FakeTime()
    let clock = ServerClock(clock: time)
    XCTAssertEqual(clock.nowMs, time.wallMs())
    XCTAssertNil(clock.gapToRecordMs)
    clock.observe(answer(time.wallMs() + hour))
    XCTAssertEqual(clock.offsetMs, hour)
    XCTAssertEqual(clock.gapToRecordMs, hour)
    time.moveWallClock(byMs: 5_000)
    XCTAssertEqual(clock.nowMs, time.wallMs() + hour)
    // The user sets the phone right.
    time.moveWallClock(byMs: hour - 5_000)
    clock.observe(answer(time.wallMs()))
    XCTAssertEqual(clock.offsetMs, 0)
    clock.observe(answer(time.wallMs() - hour))
    XCTAssertEqual(clock.offsetMs, -hour)
  }

  func testAGapUnderAMinuteIsNone() {
    let time = FakeTime()
    let clock = ServerClock(clock: time)
    clock.observe(answer(time.wallMs() + 59_000))
    XCTAssertEqual(clock.offsetMs, 0)
    XCTAssertEqual(clock.gapToRecordMs, 0, "known, and none")
    clock.observe(answer(time.wallMs() + 60_000))
    XCTAssertEqual(clock.offsetMs, 60_000)
  }

  func testAnswersThatAreNotTheServersTellNothing() {
    let time = FakeTime()
    let clock = ServerClock(clock: time)
    clock.observe(["date": HttpDateText.text(ms: time.wallMs() + hour)])
    clock.observe(["date": "not a date", "x-request-id": "r"])
    clock.observe(["x-request-id": "r"])
    clock.observe([:])
    XCTAssertFalse(clock.isKnown)
    XCTAssertEqual(clock.offsetMs, 0)
  }

  func testTheTimesOfAnEventMoveByTheGapOfTheirMoment() {
    let time = FakeTime()
    let clock = ServerClock(clock: time)
    let at = "2026-12-01T21:00:00.000Z"
    let noted: JsonObject = [
      "event_name": .string("a"), "client_timestamp": .string(at), ServerClock.eventGapKey: .int(0),
      "open_at": .string(at), ServerClock.openGapKey: .int(hour),
    ]
    let bare: JsonObject = ["client_timestamp": .string(at), "open_at": .string(at)]
    // While no answer has told the time everything goes as it is.
    XCTAssertEqual(
      clock.eventToSend(noted), ["event_name": .string("a"), "client_timestamp": .string(at), "open_at": .string(at)])

    clock.observe(answer(time.wallMs() + 3 * hour))
    XCTAssertEqual(
      clock.eventToSend(noted),
      [
        "event_name": .string("a"), "client_timestamp": .string(at), "open_at": .string("2026-12-01T22:00:00.000Z"),
      ])
    XCTAssertEqual(
      clock.eventToSend(bare),
      ["client_timestamp": .string("2026-12-02T00:00:00.000Z"), "open_at": .string("2026-12-02T00:00:00.000Z")])
    XCTAssertEqual(clock.eventToSend(["client_timestamp": .string("soon")]), ["client_timestamp": .string("soon")])
    XCTAssertEqual(clock.eventToSend(["open_at": .null]), ["open_at": .null])
  }

  /// A damaged file must not close the app. The gap in it counts as not noted.
  func testANotedGapThatCannotBe() {
    let time = FakeTime()
    let clock = ServerClock(clock: time)
    clock.observe(answer(time.wallMs() + hour))
    for gap: Json in [.int(.max), .int(.min), .int(.max - 5), .int(1_000_000_000_000_000), .double(1e300), .null] {
      XCTAssertEqual(
        clock.eventToSend(["client_timestamp": .string("2026-12-01T21:00:00.000Z"), ServerClock.eventGapKey: gap]),
        ["client_timestamp": .string("2026-12-01T22:00:00.000Z")], gap.text)
    }
    for ms: Int64 in [.max, .min] {
      _ = ServerClock.moved("9999-12-31T23:59:59.999Z", byMs: ms)
      _ = ServerClock.moved("0000-01-01T00:00:00.000Z", byMs: ms)
    }
  }

  // MARK: - The text of a failure

  func testFailures() {
    let cases: [(URLError.Code, TransportFailure)] = [
      (.timedOut, .timeout), (.cannotFindHost, .dns), (.dnsLookupFailed, .dns), (.secureConnectionFailed, .tls),
      (.serverCertificateUntrusted, .tls), (.appTransportSecurityRequiresSecureConnection, .tls),
      (.notConnectedToInternet, .connection), (.networkConnectionLost, .connection),
      (.cannotConnectToHost, .connection), (.badServerResponse, .connection),
    ]
    for (code, kind) in cases { XCTAssertEqual(TransportException(URLError(code)).kind, kind, "\(code)") }
    XCTAssertEqual(
      TransportException(URLError(.cannotFindHost)).text, "the host was not found (NSURLErrorDomain -1003)")
  }

  /// The system's text and its details can hold the address.
  func testAFailureNamesNoAddress() {
    let url = "https://api.adto.app/api/v1/attribution?device_id=a1b2c3d4e5f60718"
    let details: [String: Any] = [
      NSLocalizedDescriptionKey: "no answer from \(url)", NSURLErrorFailingURLStringErrorKey: url,
    ]
    for domain in [NSURLErrorDomain, NSPOSIXErrorDomain, "Other"] {
      let text = TransportException(NSError(domain: domain, code: -1005, userInfo: details)).text
      XCTAssertFalse(text.contains("a1b2c3d4e5f60718") || text.contains("adto.app") || text.contains("device_id"), text)
    }
  }
}
