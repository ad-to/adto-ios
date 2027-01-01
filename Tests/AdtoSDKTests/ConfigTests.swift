import Foundation
import XCTest

@testable import AdtoSDK

final class ConfigTests: XCTestCase {
  func testDefaults() {
    let config = AdtoConfig(apiKey: "k")
    XCTAssertTrue(config.enabled)
    XCTAssertTrue(config.persistDeviceId)
    XCTAssertFalse(config.debugLogging)
    XCTAssertNil(config.environment)
    XCTAssertTrue(config.collectsDeviceTier)
    XCTAssertNil(config.appleAdsSetting, "the dashboard decides")
    // Left to the dashboard.
    XCTAssertNil(config.pasteboardSetting)
    XCTAssertNil(config.appleAdReportsSetting)
    XCTAssertNil(config.advertisingIdProvider)
    XCTAssertFalse(config.collectsAdId)
    XCTAssertEqual(config.effectiveBaseUrl, "https://api.adto.app")
    XCTAssertEqual(config.effectiveLinkRootDomain, "adto.app")
  }

  func testASetIsExact() {
    var config = AdtoConfig(apiKey: "k")
    config.collect = []
    XCTAssertFalse(config.collectsDeviceTier)
    XCTAssertEqual(config.appleAdsSetting, false)
    XCTAssertEqual(config.appleAdReportsSetting, false)
    XCTAssertEqual(config.pasteboardSetting, false)
    config.collect = [.deviceTier, .pasteboard, .appleSearchAdsToken]
    XCTAssertTrue(config.collectsDeviceTier)
    XCTAssertEqual(config.appleAdsSetting, true)
    XCTAssertEqual(config.pasteboardSetting, true)
    XCTAssertEqual(config.appleAdReportsSetting, false)
    config.collect = [.appleAdReports]
    XCTAssertEqual(config.appleAdReportsSetting, true)
    XCTAssertEqual(config.appleAdsSetting, false)
  }

  func testTheAdvertisingIDNeedsAProviderAndAPlaceInTheList() {
    var config = AdtoConfig(apiKey: "k")
    config.collect = [.adId]
    XCTAssertFalse(config.collectsAdId, "no provider")
    config.advertisingIdProvider = { nil }
    XCTAssertTrue(config.collectsAdId)
    config.collect = nil
    XCTAssertTrue(config.collectsAdId, "a provider is enough")
    config.collect = [.deviceTier]
    XCTAssertFalse(config.collectsAdId)
  }

  func testAddresses() {
    var config = AdtoConfig(apiKey: "k")
    config.baseUrl = " http://localhost:3000// "
    XCTAssertEqual(config.effectiveBaseUrl, "http://localhost:3000")
    XCTAssertNil(config.effectiveLinkRootDomain, "the host of the API")
    config.linkRootDomain = "links.example."
    XCTAssertEqual(config.effectiveLinkRootDomain, "links.example")
    config.baseUrl = " "
    XCTAssertEqual(config.effectiveBaseUrl, "https://api.adto.app")
  }
}
