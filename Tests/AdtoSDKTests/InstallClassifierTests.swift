import XCTest

@testable import AdtoSDK

final class InstallClassifierTests: XCTestCase {
  private static let day: Int64 = 86_400_000
  private static let start: Int64 = 1_760_000_000_000

  private func state(
    first: Int64? = nil, documents: Int64? = nil, executable: Int64? = nil, library: Int64? = nil
  ) -> String? {
    func ms(_ days: Int64?) -> Int64? { days.map { Self.start + $0 } }
    return InstallClassifier.state(
      InstallDates(
        executableCreatedMs: ms(executable), libraryCreatedMs: ms(library), documentsCreatedMs: ms(documents),
        firstInstallMs: ms(first), latestInstallMs: nil))
  }

  func testAFirstInstallMoreThanADayOlderThanTheAppsFolderIsAReinstall() {
    let day = Self.day
    XCTAssertEqual(state(first: 0, documents: 10 * day, executable: 10 * day, library: 10 * day), "reinstall")
    XCTAssertEqual(state(first: 0, documents: day + 1, executable: day, library: day), "reinstall")
    XCTAssertEqual(state(first: 0, documents: day, executable: day, library: day), "install")
    XCTAssertEqual(state(first: 0, documents: 1_000, executable: 0, library: 0), "install", "saved in this install")
    // Also when the app was updated after that.
    XCTAssertEqual(state(first: 0, documents: 10 * day, executable: 20 * day, library: 10 * day), "reinstall")
  }

  func testAnAppMoreThanADayNewerThanItsFolderIsAnUpdate() {
    let day = Self.day
    XCTAssertEqual(state(executable: 5 * day, library: 0), "update")
    XCTAssertEqual(state(executable: day + 1, library: 0), "update")
    XCTAssertEqual(state(executable: day, library: 0), "install")
    XCTAssertEqual(state(first: 0, documents: 0, executable: 5 * day, library: 0), "update")
  }

  func testWithOnlyTheDateOfAFolderItIsAnInstall() {
    XCTAssertEqual(state(documents: 0), "install")
    XCTAssertEqual(state(library: 0), "install")
    XCTAssertNil(state(executable: 0))
    XCTAssertNil(state(first: 0))
    XCTAssertNil(state())
  }
}
