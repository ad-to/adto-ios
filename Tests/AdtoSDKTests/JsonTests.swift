import Foundation
import XCTest

@testable import AdtoSDK

final class JsonTests: XCTestCase {
  func testAnObjectKeepsTheOrderOfItsKeys() {
    var object: JsonObject = ["b": .int(1), "a": .string("x"), "left_out": nil, "null": .null]
    object["c"] = .bool(true)
    object["b"] = .int(2)
    object["a"] = nil
    XCTAssertEqual(Json.object(object).text, #"{"b":2,"null":null,"c":true}"#)
  }

  /// The other AdTo SDKs write their files with the same rules.
  func testTextIsWrittenAsTheOtherSDKsWriteIt() {
    XCTAssertEqual(
      Json.string("a/b \"q\" \\ \u{8}\t\n\u{C}\r\u{1}\u{1F} é 🎁").text,
      #""a/b \"q\" \\ \b\t\n\f\r\u0001\u001f é 🎁""#)
    XCTAssertEqual(Json.array([.double(2), .double(12.5), .int(-3), .double(.nan)]).text, "[2.0,12.5,-3,null]")
  }

  func testReading() {
    let json = Json(#"{"b":[1,2.5,true,null,"x"],"a":{"n":9007199254740993}}"#)
    XCTAssertEqual(
      json,
      .object([
        "a": .object(["n": .int(9_007_199_254_740_993)]),
        "b": .array([.int(1), .double(2.5), .bool(true), .null, .string("x")]),
      ]))
    XCTAssertEqual(json?.object?["b"]?.array?.count, 5)
    XCTAssertEqual(Json("3"), .int(3))
    XCTAssertEqual(Json("\u{FEFF}[]"), .array([]))
    // 0 and 1 are numbers, true and false are not.
    XCTAssertEqual(Json("[0,1,false,true]"), .array([.int(0), .int(1), .bool(false), .bool(true)]))
  }

  func testWhatIsNoJSONIsNilAndNeverACrash() {
    for text in ["", "{", "<html>", #"{"a":}"#, "undefined", "{'a':1}"] {
      XCTAssertNil(Json(text), text)
    }
    var broken = Data(#"{"a":""#.utf8)
    broken.append(contentsOf: [0xFF, 0x22, 0x7D])
    XCTAssertEqual(Json(broken), .object(["a": .string("\u{FFFD}")]))
  }

  func testAValueOfAnotherTypeIsNil() {
    XCTAssertNil(Json.string("1").int)
    XCTAssertNil(Json.int(1).string)
    XCTAssertNil(Json.int(1).bool)
    XCTAssertEqual(Json.double(3.9).int, 3)
    XCTAssertNil(Json.double(1e300).int)
    XCTAssertNil(Json.double(.nan).int)
  }

  func testValuesOfTheApp() {
    let data: [String: AdtoValue] = [
      "plan": "pro", "seats": 3, "price": 9.5, "trial": false, "none": nil, "tags": ["a", 2],
      "more": ["b": 1, "a": .double(.infinity)], "bad": .double(.nan), "list": [.double(.nan), 1],
      "at": .date(IsoTime.date(ms: 1_798_200_000_123)),
    ]
    XCTAssertEqual(
      Json.object(JsonObject(data)).text,
      #"{"at":"2026-12-25T12:00:00.123Z","list":[null,1],"more":{"b":1},"none":null,"plan":"pro","price":9.5,"#
        + #""seats":3,"tags":["a",2],"trial":false}"#)
    XCTAssertEqual(
      Json(#"{"a":[1,"x",null,true,1.5,{"b":2}]}"#)?.object?.values,
      ["a": [1, "x", nil, true, 1.5, ["b": 2]]])
  }
}

final class IsoTimeTests: XCTestCase {
  private let utc = TimeZone(identifier: "UTC")!

  func testWriting() {
    XCTAssertEqual(IsoTime.text(ms: 1_798_200_000_007), "2026-12-25T12:00:00.007Z")
    XCTAssertEqual(IsoTime.text(ms: 0), "1970-01-01T00:00:00.000Z")
    XCTAssertEqual(IsoTime.text(ms: -1), "1969-12-31T23:59:59.999Z")
    XCTAssertEqual(IsoTime.day(ms: 1_798_200_000_007), "2026-12-25")
  }

  func testWhatIsWrittenIsReadAgain() {
    var ms: Int64 = -62_167_219_200_000
    while ms < 253_402_300_799_999 {
      XCTAssertEqual(IsoTime.ms(IsoTime.text(ms: ms)), ms)
      ms += 86_400_000 * 97 + 12_345_678
    }
  }

  /// Foundation knows the calendar too.
  func testTheCalendarIsThatOfFoundation() {
    let format = ISO8601DateFormatter()
    format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    for day in stride(from: Int64(-30_000), to: 60_000, by: 37) {
      let ms = day * 86_400_000 + 3_723_004
      XCTAssertEqual(IsoTime.text(ms: ms), format.string(from: IsoTime.date(ms: ms)))
    }
  }

  func testReading() {
    let noon = 1_798_200_000_000 as Int64
    let cases: [String: Int64?] = [
      "2026-12-25T12:00:00Z": noon,
      "2026-12-25T12:00:00.1Z": noon + 100,
      "2026-12-25T12:00:00.123456Z": noon + 123,
      "2026-12-25T12:00:00.123456789Z": noon + 123,
      "2026-12-25 12:00:00.123Z": noon + 123,
      "2026-12-25T14:00:00+02:00": noon,
      "2026-12-25T06:30:00-0530": noon,
      "2026-12-25T14:00+02": noon,
      " 2026-12-25T12:00:00Z\n": noon,
      "2026-12-25": noon - 43_200_000,
      "2028-02-29T00:00:00Z": 1_835_395_200_000,
      "2026-02-29T00:00:00Z": nil,
      "2026-13-01": nil,
      "2026-12-25T24:00:00Z": nil,
      "2026-12-25T12:00:00.Z": nil,
      "2026-12-25T12:00:00.1234567891Z": nil,
      "2026-12-25T12:00:00Zx": nil,
      "2026-12-25T": nil,
      "25.12.2026": nil,
      "": nil,
    ]
    for (text, ms) in cases { XCTAssertEqual(IsoTime.ms(text, zone: utc), ms, text) }
  }

  /// Files of earlier versions hold such times.
  func testATimeWithoutAZoneIsTheOneOfThePhone() throws {
    let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
    XCTAssertEqual(IsoTime.ms("2026-12-25T13:00:00.000", zone: berlin), 1_798_200_000_000)
    XCTAssertEqual(IsoTime.ms("2026-07-01T14:00:00", zone: berlin), IsoTime.ms("2026-07-01T12:00:00Z"))
    // One minute before and one after the clocks go forward.
    XCTAssertEqual(IsoTime.ms("2026-03-29T01:59:00", zone: berlin), IsoTime.ms("2026-03-29T00:59:00Z"))
    XCTAssertEqual(IsoTime.ms("2026-03-29T03:01:00", zone: berlin), IsoTime.ms("2026-03-29T01:01:00Z"))
  }

  func testADateThatNoClockShowsIsNoCrash() {
    XCTAssertEqual(IsoTime.ms(Date(timeIntervalSince1970: .infinity)), 0)
    XCTAssertEqual(IsoTime.ms(Date.distantFuture), 64_092_211_200_000)
    XCTAssertEqual(IsoTime.ms(Date(timeIntervalSince1970: 1e300)), 253_402_300_799_999)
    XCTAssertEqual(IsoTime.ms(Date(timeIntervalSince1970: 1_798_200_000.123)), 1_798_200_000_123)
  }
}
