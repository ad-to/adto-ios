import Foundation
import XCTest

@testable import AdtoSDK

final class RepositoryTests: XCTestCase {
  func testTheVersionIsTheNewestInTheChangelog() throws {
    let changelog = try Repository.text("CHANGELOG.md")
    // Changes that wait for the next version stand above it.
    let newest = changelog.split(separator: "\n").first { $0.hasPrefix("## [") && $0 != "## [Unreleased]" }
    XCTAssertEqual(newest?.dropFirst(4).prefix { $0 != "]" }, SDKVersion.current[...])
    XCTAssertEqual(SDKVersion.identity, "adto-ios/\(SDKVersion.current)")
  }
}
