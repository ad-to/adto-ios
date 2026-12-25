import Foundation
import XCTest

@testable import AdtoSDK

/// Values as the phone could return them, the right ones and the wrong ones.
final class LooseValueTests: XCTestCase {
  func testReadsEveryKindOfNumber() {
    let expected: Int64 = 1_760_000_000_000
    let values: [Any] = [
      Int64(1_760_000_000_000), Int(1_760_000_000_000), UInt64(1_760_000_000_000), 1_760_000_000_000.9,
      NSNumber(value: 1_760_000_000_000), "1760000000000", " 1760000000000\n",
    ]
    for value in values {
      XCTAssertEqual(LooseValue.epochMs(value), expected, "\(type(of: value)) \(value)")
    }
  }

  func testAWrongNumberIsNil() {
    let values: [Any?] = [
      nil, 0, -5, Double.nan, Double.infinity, -Double.infinity, 1e300, UInt64.max, true, NSNumber(value: true),
      "", "soon", "12.5", "99999999999999999999999", NSNull(), Date(), Data(), [1_760_000_000_000],
      ["ms": 1_760_000_000_000],
    ]
    for value in values {
      XCTAssertNil(LooseValue.epochMs(value), "\(String(describing: value))")
    }
  }

  func testAnImpossibleDateIsNil() {
    let dates: [Date?] = [
      nil, Date(timeIntervalSince1970: 0), .distantPast, Date(timeIntervalSince1970: .nan),
      Date(timeIntervalSince1970: .infinity),
    ]
    for date in dates {
      XCTAssertNil(LooseValue.epochMs(date), "\(String(describing: date?.timeIntervalSince1970))")
    }
    XCTAssertEqual(LooseValue.epochMs(Date(timeIntervalSince1970: 1.5)), 1500)
  }

  func testTextIsTrimmedAndNeverEmpty() {
    XCTAssertEqual(LooseValue.text(" 2.4.0\n"), "2.4.0")
    let values: [Any?] = [nil, "", "  \n", 42, true, NSNull(), ["2.4.0"], Data("2.4.0".utf8)]
    for value in values {
      XCTAssertNil(LooseValue.text(value), "\(String(describing: value))")
    }
  }
}
