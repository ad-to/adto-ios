import XCTest

@testable import AdtoSDK

/// "The phone was active today", once per day of the server.
final class PingTests: XCTestCase {
  private static let day: Int64 = 86_400_000
  private static let today = "2026-12-25"
  private static let phone = "0A1B2C3D-0000-4000-8000-000000000001"

  private func day(_ h: Harness) async -> String? { await h.core { $0.state.pingDay } }

  func testTheFirstScreenPings() async throws {
    let h = Harness()
    await h.start()
    XCTAssertEqual(h.server.lines, [], "no screen yet")
    await h.sceneActive()
    XCTAssertEqual(
      h.server.pings, [["app_version": .string("1.0.0"), "device_id": .string(Self.phone), "os": .string("ios")]])
    let day = await day(h)
    XCTAssertEqual(day, Self.today)
    XCTAssertEqual(h.savedState?["ping_day"], .string(Self.today))
    await h.becameActive()
    await h.relaunch()
    await h.open()
    XCTAssertEqual(h.server.pings.count, 0, "once a day")
    await h.relaunch()
    await h.advance(Self.day)
    await h.open()
    XCTAssertEqual(h.server.pings.count, 1)
    let next = await self.day(h)
    XCTAssertEqual(next, "2026-12-26")
  }

  func testWithoutTheDeviceTierThereIsNoPing() async {
    var config = Harness.config
    config.collect = []
    let h = Harness()
    await h.start(config)
    await h.sceneActive()
    XCTAssertEqual(h.server.pings.count, 0)
    XCTAssertFalse(h.device.reads.contains(.deviceID))
  }

  func testAPhoneWithoutAnIdIsNotCounted() async {
    let h = Harness()
    h.device.values.vendorID = nil
    await h.open()
    XCTAssertEqual(h.server.pings.count, 0)
    let day = await day(h)
    XCTAssertNil(day)
  }

  func testWithoutTheAppInfoThePingGoesAllTheSame() async {
    let h = Harness()
    h.saveSettings()
    let hold = h.device.hold(.appInfo)
    await h.open()
    await h.advance(2_999)
    XCTAssertEqual(h.server.pings.count, 0)
    await h.advance(1)
    XCTAssertEqual(h.server.pings, [["device_id": .string(Self.phone), "os": .string("ios")]])
    hold.release()
  }

  func testAPingThatDidNotArriveGoesWithTheNextLaunch() async {
    for reply in [FakeServer.Reply.fails(.dns), .error(503, "x"), .error(400, "x"), .error(401, "stale_timestamp")] {
      let h = Harness()
      h.server.reply(to: FakeServer.pings, reply)
      await h.open()
      await h.advance(3_600_000)
      XCTAssertEqual(h.server.pings.count, 1, "not at once")
      let day = await day(h)
      XCTAssertNil(day)
      await h.relaunch()
      h.server.reply(to: FakeServer.pings, .json(#"{"ok":true}"#))
      await h.open()
      XCTAssertEqual(h.server.pings.count, 1)
    }
  }

  /// The answer tells a wrong clock what day it is, also when it refuses.
  func testAClockThatIsWrongDoesNotSendThePingAgainAtOnce() async {
    let h = Harness()
    h.server.aheadMs = 2 * Self.day
    h.saveSettings()
    let hold = h.server.holdAnswers(to: FakeServer.installs)
    h.server.reply(to: FakeServer.pings, .error(401, "stale_timestamp"))
    await h.open()
    XCTAssertEqual(h.server.pings.count, 1)
    hold.release()
    await h.settle()
    XCTAssertEqual(h.server.pings.count, 1)
  }

  func testTheDayIsTheServersAsItsAnswerTold() async {
    let h = Harness()
    h.server.aheadMs = Self.day
    await h.open()
    XCTAssertEqual(h.server.pings.count, 1)
    let day = await day(h)
    XCTAssertEqual(day, "2026-12-26")
  }

  func testAYesPingsToo() async throws {
    let h = Harness()
    await h.open(enabled: false)
    XCTAssertEqual(h.server.lines, [])
    XCTAssertEqual(h.device.reads, [])
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.server.pings.count, 1)
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.server.pings.count, 1)
  }

  // MARK: - A no at every place

  func testANoDuringAReadStopsThePing() async throws {
    for read in [FakeDevice.Read.deviceID, .appInfo] {
      let h = Harness()
      h.saveSettings()
      let hold = h.device.hold(read)
      await h.open()
      try await h.adto.setEnabled(false)
      hold.release()
      await h.advance(60_000)
      XCTAssertEqual(h.server.lines, [], "\(read)")
      try await h.adto.setEnabled(true)
      await h.settle()
      XCTAssertEqual(h.server.pings.count, 1, "\(read)")
    }
  }

  func testANoBeforeThePingLeavesStopsIt() async throws {
    let h = Harness()
    let start = h.server.holdStart(of: FakeServer.pings)
    await h.open()
    try await h.adto.setEnabled(false)
    start.release()
    await h.settle()
    XCTAssertEqual(h.server.pings.count, 0)
    XCTAssertTrue(h.server.notSent.contains("POST \(FakeServer.pings)"))

    let other = Harness()
    let connection = other.server.holdConnection(to: FakeServer.pings)
    await other.open()
    try await other.adto.setEnabled(false)
    connection.release()
    await other.settle()
    XCTAssertEqual(other.server.pings.count, 0)
    let day = await day(other)
    XCTAssertNil(day)
  }

  /// The server has counted the day.
  func testAnAnswerAfterANoCounts() async throws {
    let h = Harness()
    let hold = h.server.holdAnswers(to: FakeServer.pings)
    await h.open()
    try await h.adto.setEnabled(false)
    hold.release()
    await h.settle()
    XCTAssertEqual(h.savedState?["ping_day"], .string(Self.today))
    XCTAssertEqual(h.savedState?["enabled"], .bool(false))
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.server.pings.count, 1)
  }
}
