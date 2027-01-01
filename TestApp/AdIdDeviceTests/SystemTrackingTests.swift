import AdtoSDK
import UIKit
import XCTest

@testable import AdtoAdId
@testable import TestAppAdId

/// The product as an app uses it, with the real iOS. Nobody can answer a question here, so the
/// app has no text for it.
final class SystemTrackingTests: XCTestCase {
  /// `denied` on a simulator that has "Allow Apps to Request to Track" off.
  private static func checkThatThereIsNoPermission() {
    XCTAssertTrue([.notDetermined, .denied, .restricted].contains(AdtoAdId.trackingStatus()))
  }

  func testWithoutThePermissionThereIsNoID() async throws {
    Self.checkThatThereIsNoPermission()
    let answer = try await AdIdApp.config.advertisingIdProvider?()
    let id = try XCTUnwrap(answer)
    XCTAssertNil(id.id)
    XCTAssertTrue(id.limited)
  }

  /// iOS ends an app that asks without the text, so this test would not come back.
  func testAnAppWithoutTheTextIsNotEnded() async {
    XCTAssertFalse(SystemTrackingPhone().hasUsageText)
    let before = AdtoAdId.trackingStatus()
    let status = await AdtoAdId.requestTracking()
    XCTAssertEqual(status, before)
  }

  /// The app is found by the name of a method. The wait itself is tested in `ActivationTests`.
  @MainActor
  func testTheAppIsFoundAndItsStateIsRead() async {
    let isActive = await becomesTrue { UIApplication.shared.applicationState == .active }
    XCTAssertTrue(isActive)
    XCTAssertTrue(SystemTrackingPhone.isActive)
  }

  func testThePrivacyManifestIsInTheApp() throws {
    let url = try XCTUnwrap(Bundle.main.url(forResource: "adto-ios_AdtoAdId", withExtension: "bundle"))
    let bundle = try XCTUnwrap(Bundle(url: url))
    XCTAssertNotNil(bundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
  }
}
