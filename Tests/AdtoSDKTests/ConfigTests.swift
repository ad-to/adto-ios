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
    XCTAssertEqual(config.effectiveBaseUrl, "https://api.adto.app")
    XCTAssertEqual(config.effectiveLinkRootDomain, "adto.app")
  }

  func testASetIsExact() {
    var config = AdtoConfig(apiKey: "k")
    config.collect = []
    XCTAssertFalse(config.collectsDeviceTier)
    XCTAssertEqual(config.appleAdsSetting, false)
    XCTAssertEqual(config.pasteboardSetting, false)
    config.collect = [.deviceTier, .pasteboard, .appleSearchAdsToken]
    XCTAssertTrue(config.collectsDeviceTier)
    XCTAssertEqual(config.appleAdsSetting, true)
    XCTAssertEqual(config.pasteboardSetting, true)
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
