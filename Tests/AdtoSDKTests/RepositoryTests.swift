import Foundation
import XCTest

@testable import AdtoSDK

final class RepositoryTests: XCTestCase {
  func testTheVersionIsTheNewestInTheChangelog() throws {
    let changelog = try Repository.text("CHANGELOG.md")
    let newest = changelog.split(separator: "\n").first { $0.hasPrefix("## [") }
    XCTAssertEqual(newest?.dropFirst(4).prefix { $0 != "]" }, SDKVersion.current[...])
    XCTAssertEqual(SDKVersion.identity, "adto-ios/\(SDKVersion.current)")
  }

  /// The parsers come later. This makes sure that the files they will be tested
  /// with are found and are JSON.
  func testTheSharedFixturesCanBeRead() throws {
    let wire = try FileManager.default.contentsOfDirectory(
      atPath: Repository.root.appendingPathComponent("Tests/Fixtures/wire").path)
    XCTAssertFalse(wire.isEmpty)
    for name in wire {
      XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Repository.data("Tests/Fixtures/wire/\(name)")), name)
    }
    let links = try JSONSerialization.jsonObject(with: Repository.data("Tests/Fixtures/url-cases.json"))
    let cases = (links as? [String: Any])?["cases"] as? [[String: Any]]
    XCTAssertEqual(cases?.isEmpty, false)
  }
}
