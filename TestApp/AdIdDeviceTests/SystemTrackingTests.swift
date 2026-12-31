import AdtoSDK
import UIKit
import XCTest

@testable import AdtoAdId
@testable import TestAppAdId

/// The product as an app uses it, with the real iOS. Nobody can answer a question here, so the
/// app has no text for it.
final class SystemTrackingTests: XCTestCase {
  func testWithoutThePermissionThereIsNoID() async throws {
    XCTAssertEqual(AdtoAdId.trackingStatus(), .notDetermined)
    let answer = try await AdIdApp.config.advertisingIdProvider?()
    let id = try XCTUnwrap(answer)
    XCTAssertNil(id.id)
    XCTAssertTrue(id.limited)
  }

  /// iOS ends an app that asks without the text, so this test would not come back.
  func testAnAppWithoutTheTextIsNotEnded() async {
    XCTAssertFalse(SystemTrackingPhone().hasUsageText)
    let status = await AdtoAdId.requestTracking()
    XCTAssertEqual(status, .notDetermined)
  }

  @MainActor
  func testTheWaitEndsWhenTheAppBecomesActive() async {
    let phone = SystemTrackingPhone()
    await phone.untilActive()
    XCTAssertEqual(UIApplication.shared.applicationState, .active)
  }

  func testThePrivacyManifestIsInTheApp() throws {
    let url = try XCTUnwrap(Bundle.main.url(forResource: "adto-ios_AdtoAdId", withExtension: "bundle"))
    let bundle = try XCTUnwrap(Bundle(url: url))
    XCTAssertNotNil(bundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
  }
}
