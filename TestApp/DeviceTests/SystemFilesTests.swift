import XCTest

@testable import AdtoSDK

/// What the SDK leaves in the app: its state folder and its privacy manifest.
final class SystemFilesTests: XCTestCase {
  func testTheStateFolder() async throws {
    let state = StateDirectory.system
    let folder = try XCTUnwrap(state.folder)
    XCTAssertEqual(folder.path, NSHomeDirectory() + "/Library/Application Support/adto")

    try await state.write(Data("{}".utf8), to: .install)
    let saved = try await state.read(.install)
    XCTAssertEqual(saved, Data("{}".utf8))
    let isExcluded = try URL(fileURLWithPath: folder.path)
      .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
    XCTAssertEqual(isExcluded, true)
    try await state.delete(.install)
  }

  func testThePrivacyManifestIsInTheApp() throws {
    let bundle = try XCTUnwrap(Bundle.main.url(forResource: "adto-ios_AdtoShared", withExtension: "bundle"))
    let manifest = try Data(contentsOf: bundle.appendingPathComponent("PrivacyInfo.xcprivacy"))
    let source = try Repository.data("Sources/AdtoShared/Copied/PrivacyInfo.xcprivacy")
    XCTAssertEqual(try plist(manifest), try plist(source))
  }

  private func plist(_ data: Data) throws -> NSDictionary {
    try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary)
  }
}
