import Foundation
import XCTest

@testable import AdtoSDK

final class EventMetadataTests: XCTestCase {
  private func text(_ data: [String: AdtoValue]) -> String? { EventMetadata.json(data).map { Json.object($0).text } }

  func testWhatJSONHasPassesUnchanged() {
    XCTAssertEqual(
      text(["s": "x/ü", "i": 3, "d": 1.5, "b": true, "n": nil, "list": [1, "a", []], "map": ["k": "v", "a": [:]]]),
      #"{"b":true,"d":1.5,"i":3,"list":[1,"a",[]],"map":{"a":{},"k":"v"},"n":null,"s":"x/ü"}"#)
    XCTAssertEqual(text([:]), "{}")
  }

  func testWhatJSONLacksIsLeftOutOrNullInAList() {
    XCTAssertEqual(
      text([
        "at": .date(IsoTime.date(ms: 1_797_325_200_000)), "nan": .double(.nan), "inf": .double(.infinity),
        "list": [.double(.nan), 1, .date(IsoTime.date(ms: 0))], "map": ["bad": .double(-.infinity)],
      ]),
      #"{"at":"2026-12-15T09:00:00.000Z","list":[null,1,"1970-01-01T00:00:00.000Z"],"map":{}}"#)
  }

  /// As in the other AdTo SDKs: 32 objects and lists around a value are kept.
  func testWhatIsNestedTooDeepIsLeftOut() {
    /// An object in an object, so many times.
    func objects(_ count: Int) -> [String: AdtoValue] {
      (1..<count).reduce(["v": 1]) { inner, _ in ["o": .object(inner)] }
    }
    XCTAssertEqual(text(objects(32))?.contains(#"{"v":1}"#), true)
    XCTAssertEqual(text(objects(33))?.contains("{}"), true)
    XCTAssertEqual(text(objects(33))?.contains("v"), false)
    XCTAssertEqual(text(objects(500)), text(objects(33)))
    let lists = (1..<500).reduce(AdtoValue.array([1, 2])) { inner, _ in .array([inner]) }
    XCTAssertEqual(
      text(["l": lists, "ok": 1]),
      #"{"l":"# + String(repeating: "[", count: 32) + "null" + String(repeating: "]", count: 32) + #","ok":1}"#)
  }

  func testAListThatIsTooLongIsLeftOut() {
    let long = AdtoValue.array(Array(repeating: 1, count: EventMetadata.maxListItems + 1))
    XCTAssertEqual(text(["long": long, "lists": [long, 1], "ok": 1]), #"{"lists":[null,1],"ok":1}"#)
  }

  /// The work ends at the limit. Without it this test would not end.
  func testDataLargerThanAnEventIsNone() {
    XCTAssertNil(text(["l": .array(EventTests.endless)]))
    let objects = (0..<30).reduce(AdtoValue.int(1)) { inner, _ in ["a": inner, "b": inner, "c": inner] }
    XCTAssertNil(text(["o": objects]))
    let keys = (0..<200_000).map { ("key \($0)", AdtoValue.int($0)) }
    XCTAssertNil(text(Dictionary(uniqueKeysWithValues: keys)))
    XCTAssertNil(text(["s": .string(String(repeating: "x", count: 32 * 1_024))]))
  }

  /// The first look at the size must never drop what would have fitted.
  func testDataThatFitsIsKept() {
    let limit = EventQueue.maxEventBytes
    let data: [[String: AdtoValue]] = [
      ["s": .string(String(repeating: "x", count: limit - 8))],
      ["l": .array(Array(repeating: 1, count: 16_380))],
      ["l": .array(Array(repeating: [:], count: 10_000))],
      ["l": .array(Array(repeating: [], count: 10_000))],
      ["l": .array(Array(repeating: ["": 1], count: 4_500))],
      Dictionary(uniqueKeysWithValues: (1_000..<4_600).map { ("\($0)", 1) }),
      Dictionary(uniqueKeysWithValues: (0..<50_000).map { ("\($0)", .double(.nan)) }),
    ]
    for data in data {
      let text = text(data)
      XCTAssertNotNil(text)
      XCTAssertLessThanOrEqual(text?.utf8.count ?? 0, limit)
    }
  }
}

final class ScreenParamsTests: XCTestCase {
  private func text(_ params: [String: AdtoValue]) -> String? { ScreenParams.json(params).map { Json.object($0).text } }

  func testTextsNumbersAndBooleansAreKept() {
    XCTAssertEqual(
      text([
        "id": 7, "price": 9.5, "ok": false, "name": "shoes", "inf": .double(.infinity), "list": [1], "map": ["a": 1],
        "none": nil, "at": .date(IsoTime.date(ms: 0)),
      ]), #"{"id":7,"name":"shoes","ok":false,"price":9.5}"#)
    XCTAssertNil(text([:]))
    XCTAssertNil(text(["x": nil]))
  }

  func testLongTextsAreCut() {
    XCTAssertEqual(
      text(["q": .string(String(repeating: "é", count: 400))]), #"{"q":"\#(String(repeating: "é", count: 256))"}"#)
    // Counted in UTF-16: 128 of these fit, and none is cut in half.
    let smiles = String(repeating: "😀", count: 200)
    XCTAssertEqual(text(["q": .string(smiles)]), #"{"q":"\#(smiles.prefix(128))"}"#)
    XCTAssertEqual(text(["q": .string("x" + smiles)]), #"{"q":"x\#(smiles.prefix(127))"}"#)
  }

  func testTheName() {
    for name in ["", "  ", "\n\t", "\u{FEFF}", "\u{A0}"] { XCTAssertNil(ScreenParams.name(name)) }
    XCTAssertEqual(ScreenParams.name(" \u{FEFF}my screen\r\n"), "my screen")
    XCTAssertEqual(
      ScreenParams.name(" " + String(repeating: "x", count: 200) + "y"), String(repeating: "x", count: 200))
  }
}
