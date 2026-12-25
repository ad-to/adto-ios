import Foundation
import XCTest

@testable import AdtoSDK

final class SettingsTests: XCTestCase {
  private static let path = "/api/v1/sdk-config"

  /// Slots that write down whether the settings were there when they started.
  private func harness(_ log: SlotLog) -> Harness {
    let h = Harness(wiring: log.wiring)
    h.server.reply(to: Self.path, .wire("sdk-config"))
    return h
  }

  private func username(_ h: Harness) async -> String? { await h.core { $0.serverSettings.current?.username } }

  // MARK: - The first launch

  func testTheFirstLaunchReadsTheSettingsBeforeAnythingStarts() async throws {
    let log = SlotLog()
    let h = harness(log)
    let answers = h.server.holdAnswers(to: Self.path)
    await h.start()
    XCTAssertEqual(h.server.lines, [], "nothing is sent before a screen is shown")
    await h.sceneActive()
    XCTAssertEqual(h.server.lines, ["GET \(Self.path)"])
    XCTAssertEqual(h.server.requests.first?.query, ["package": "app.adto.harness"])
    XCTAssertEqual(log.entries, [])
    answers.release()
    await h.settle()
    XCTAssertEqual(log.entries, ["on screen", "linksReady"])
    XCTAssertEqual(h.time.timersMs, [], "no wait is left")
    let name = await username(h)
    XCTAssertEqual(name, "acme")
  }

  func testTheFirstLaunchWaitsForAnAnswerAsSlowAsAColdConnection() async {
    let log = SlotLog()
    let h = harness(log)
    h.server.reply(to: Self.path, .wire("sdk-config", delayMs: 2_000))
    await h.start()
    await h.sceneActive()
    await h.advance(1_999)
    XCTAssertEqual(log.entries, [])
    await h.advance(1)
    XCTAssertEqual(log.entries, ["on screen", "linksReady"])
    let name = await username(h)
    XCTAssertEqual(name, "acme")
  }

  func testASlowAnswerDoesNotHoldTheStartAndIsKept() async {
    let log = SlotLog()
    let h = harness(log)
    h.server.reply(to: Self.path, .wire("sdk-config", delayMs: 20_000))
    await h.start()
    await h.sceneActive()
    await h.advance(2_499)
    XCTAssertEqual(log.entries, [])
    await h.advance(1)
    XCTAssertEqual(log.entries, ["on screen", "linksReady"])
    var name = await username(h)
    XCTAssertNil(name)
    await h.advance(20_000)
    name = await username(h)
    XCTAssertEqual(name, "acme")
    XCTAssertEqual(h.server.lines.count, 1, "the late answer is kept, not fetched again")
    XCTAssertNotNil(h.disk[.serverSettings])
  }

  func testWithoutAConnectionTheStartGoesOn() async {
    let log = SlotLog()
    let h = harness(log)
    h.server.reply(to: Self.path, .fails(.connection))
    await h.start()
    await h.sceneActive()
    XCTAssertEqual(log.entries, ["on screen", "linksReady"])
    XCTAssertNil(h.disk[.serverSettings])
  }

  func testAnAnswerThatIsNoSettingsIsNotKept() async {
    let h = harness(SlotLog())
    h.server.reply(to: Self.path, .json("[]"))
    await h.start()
    await h.sceneActive()
    XCTAssertNil(h.disk[.serverSettings])
  }

  // MARK: - Later launches

  func testALaterLaunchUsesTheFileWhileItIsFresh() async {
    let log = SlotLog()
    let h = harness(log)
    await h.start()
    await h.sceneActive()
    await h.advance(3_599_000)
    await h.relaunch()
    log.empty()
    await h.start()
    await h.sceneActive()
    XCTAssertEqual(h.server.lines, [])
    XCTAssertEqual(log.entries, ["on screen", "linksReady"])
    let name = await username(h)
    XCTAssertEqual(name, "acme")
  }

  func testAnOldFileIsUsedAtOnceAndRefreshedInTheBackground() async {
    let log = SlotLog()
    let h = harness(log)
    await h.start()
    await h.sceneActive()
    await h.advance(3_600_000)
    await h.relaunch()
    log.empty()
    h.server.reply(to: Self.path, .json(#"{"username":"other","cache_seconds":60}"#))
    let answers = h.server.holdAnswers(to: Self.path)
    await h.start()
    await h.sceneActive()
    XCTAssertEqual(log.entries, ["on screen", "linksReady"])
    var name = await username(h)
    XCTAssertEqual(name, "acme")
    answers.release()
    await h.settle()
    name = await username(h)
    XCTAssertEqual(name, "other")
  }

  /// The Flutter SDK writes the time without a zone.
  func testAFileOfAnotherSDKIsRead() async {
    let h = harness(SlotLog())
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'456'"
    let time = format.string(from: IsoTime.date(ms: h.time.wallMs() - 60_000))
    h.disk[.serverSettings] =
      #"{"fetched_at":"\#(time)","config":{"app_id":"a","username":"acme","cache_seconds":3600}}"#
    await h.start()
    await h.sceneActive()
    XCTAssertEqual(h.server.lines, [])
    let name = await username(h)
    XCTAssertEqual(name, "acme")
  }

  func testAFileThatCannotBeReadIsNoFile() async {
    for text in ["", "{", "[]", #"{"config":7}"#, nil] {
      let h = harness(SlotLog())
      h.disk[.serverSettings] = text ?? "{}"
      if text == nil { h.disk.failReads(of: .serverSettings) }
      await h.start()
      await h.sceneActive()
      XCTAssertEqual(h.server.lines, ["GET \(Self.path)"], text ?? "unreadable")
      let name = await username(h)
      XCTAssertEqual(name, "acme")
    }
  }

  func testSettingsThatCannotBeWrittenAreGoodForThisProcess() async {
    let h = harness(SlotLog())
    h.disk.failWrites(of: .serverSettings)
    await h.start()
    await h.sceneActive()
    let name = await username(h)
    XCTAssertEqual(name, "acme")
    XCTAssertNil(h.disk[.serverSettings])
  }

  // MARK: - Defaults

  func testDefaults() {
    let settings = SdkSettings([:])
    XCTAssertEqual(settings, SdkSettings())
    XCTAssertTrue(settings.oemStoreReferrers)
    XCTAssertNil(settings.readClipboardOnInstall)
    XCTAssertFalse(settings.iosTapToStore)
    XCTAssertEqual(settings.linkHosts, [])
    XCTAssertEqual(settings.environment, .live)
    XCTAssertEqual(settings.cacheSeconds, 3_600)
    XCTAssertEqual(SdkSettings(["environment": .string("test")]).environment, .test)
    XCTAssertEqual(SdkSettings(["cache_seconds": .string("60"), "ios_tap_to_store": .int(1)]), SdkSettings())
  }

  func testFresh() {
    var store = SdkSettingsStore(files: FakeDisk())
    XCTAssertFalse(store.isFresh(nowMs: 0))
    store.save(SdkSettings(), nowMs: 1_000)
    XCTAssertTrue(store.isFresh(nowMs: 3_600_999))
    XCTAssertFalse(store.isFresh(nowMs: 3_601_000))
    store.save(SdkSettings(["cache_seconds": .int(.max)]), nowMs: 1_000)
    XCTAssertTrue(store.isFresh(nowMs: 3_601_000))
    store.save(SdkSettings(["cache_seconds": .int(0)]), nowMs: 1_000)
    XCTAssertFalse(store.isFresh(nowMs: 1_000))
  }

  // MARK: - Consent

  func testNothingIsFetchedWhileCollectionIsOff() async throws {
    let log = SlotLog()
    let h = harness(log)
    await h.start(AdtoConfig(apiKey: "k", enabled: false))
    await h.sceneActive()
    XCTAssertEqual(h.server.lines, [])
    XCTAssertEqual(log.entries, ["linksReady"], "links need not wait")
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.server.lines, ["GET \(Self.path)"])
    XCTAssertEqual(log.entries, ["linksReady", "on yes"])
  }

  func testANoWhileTheStartWaits() async throws {
    let log = SlotLog()
    let h = harness(log)
    let answers = h.server.holdAnswers(to: Self.path)
    await h.start()
    await h.sceneActive()
    try await h.adto.setEnabled(false)
    answers.release()
    await h.settle()
    XCTAssertEqual(log.entries, ["off", "linksReady"])
  }

  /// The yes starts everything itself, and the wait that ends later must not
  /// start it a second time.
  func testANoAndAYesWhileTheStartWaits() async throws {
    let log = SlotLog()
    let h = harness(log)
    let answers = h.server.holdAnswers(to: Self.path)
    await h.start()
    await h.sceneActive()
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    answers.release()
    await h.advance(5_000)
    XCTAssertEqual(log.entries, ["off", "on yes", "linksReady"])
  }

  // MARK: - The account of a link

  func testTheAccountIsLookedUpOnceAndNotForLong() async throws {
    let h = harness(SlotLog())
    h.server.reply(to: Self.path, .fails(.connection), .wire("sdk-config", delayMs: 5_000))
    await h.start()
    await h.sceneActive()
    h.server.forgetRequests()

    let lookUp: @Sendable (Adto) async -> String? = { [line = h.line] _ in
      let job = await line.run { $0.core.serverSettings.accountUsername() }
      return await job()
    }
    let first = h.call(lookUp)
    let second = h.call(lookUp)
    await h.advance(1_499)
    XCTAssertFalse(first.isDone)
    await h.advance(1)
    let names = [try await first.value(), try await second.value()]
    XCTAssertEqual(names, [nil, nil])
    XCTAssertEqual(h.server.lines.count, 1)
    // The request went on, so the next link has the name at once.
    await h.advance(5_000)
    let third = h.call(lookUp)
    await h.settle()
    let name = try await third.value()
    XCTAssertEqual(name, "acme")
    XCTAssertEqual(h.server.lines.count, 1)
  }

  func testTheLatestSettingsAreTheServersOrTheLastOnes() async throws {
    let h = harness(SlotLog())
    await h.start()
    await h.sceneActive()
    h.server.reply(to: Self.path, .json(#"{"username":"other"}"#), .fails(.connection))
    for expected in ["other", "other"] {
      let call = h.call { [line = h.line] _ in
        let job = await line.run { $0.core.serverSettings.latest() }
        return await job()?.username
      }
      await h.settle()
      let name = try await call.value()
      XCTAssertEqual(name, expected)
    }
    XCTAssertEqual(h.server.lines.count, 3, "asked each time")
  }
}
