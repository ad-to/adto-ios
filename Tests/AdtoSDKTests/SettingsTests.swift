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
    XCTAssertEqual(h.time.timersMs, [EventQueue.flushIntervalMs], "no wait is left")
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

  /// The phone does not say which app this is. The start is not held longer for
  /// it, and the request goes without.
  func testAPhoneThatDoesNotAnswerDoesNotHoldTheRequest() async {
    let log = SlotLog()
    let h = harness(log)
    _ = h.device.hold(.appInfo)
    await h.start()
    await h.sceneActive()
    await h.advance(2_500)
    XCTAssertEqual(log.entries, ["on screen", "linksReady"])
    await h.advance(499)
    XCTAssertEqual(h.server.lines, [])
    await h.advance(1)
    XCTAssertEqual(h.server.lines, ["GET \(Self.path)"])
    XCTAssertEqual(h.server.requests.first?.query, [:])
    let name = await username(h)
    XCTAssertEqual(name, "acme")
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

  /// The server's text can quote what the app sent.
  func testTheLogSaysOnlyTheStatusOfAFailedRequest() async {
    for (reply, end) in [
      (FakeServer.Reply.error(403, "insufficient_scope"), "HTTP 403"), (.fails(.connection), "no answer"),
    ] {
      let h = Harness()
      var config = Harness.config
      config.debugLogging = true
      h.server.reply(to: Self.path, reply)
      await h.start(config)
      await h.sceneActive()
      XCTAssertEqual(
        h.log.debugLines.filter { $0.contains("app settings") }, ["The app settings were not refreshed (\(end))"])
      XCTAssertFalse(h.log.debugLines.contains { $0.contains("refused") })
    }
  }

  /// One without an app would be kept as settings with all the defaults.
  func testAnAnswerThatIsNoSettingsIsNotKept() async {
    for body in ["[]", "{}", "", #"{"ok":true}"#, #"{"app_id":"","username":"acme"}"#, #"{"app_id":7}"#] {
      let log = SlotLog()
      let h = harness(log)
      h.server.reply(to: Self.path, .json(body))
      await h.start()
      await h.sceneActive()
      XCTAssertNil(h.disk[.serverSettings], body)
      let isKnown = await h.core { $0.serverSettings.current != nil }
      XCTAssertFalse(isKnown, body)
      XCTAssertEqual(log.entries, ["on screen", "linksReady"], body)
    }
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
    h.server.reply(to: Self.path, .json(#"{"app_id":"a","username":"other","cache_seconds":60}"#))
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

  /// The account of another key has other links and other choices. A file of an
  /// earlier SDK does not say whose it is.
  func testSettingsBelongToOneKeyAndOneServer() async throws {
    var otherKey = Harness.config
    otherKey.apiKey = "adto_pub_another"
    var otherServer = Harness.config
    otherServer.baseUrl = "https://api.example.com"
    var sameServer = Harness.config
    sameServer.baseUrl = "https://api.adto.app/"
    for (config, isKnown) in [(otherKey, false), (otherServer, false), (sameServer, true), (Harness.config, true)] {
      let h = harness(SlotLog())
      await h.start()
      await h.sceneActive()
      let file = try XCTUnwrap(h.disk[.serverSettings])
      XCTAssertFalse(file.contains(Harness.config.apiKey))
      await h.relaunch()
      await h.start(config)
      let name = await username(h)
      XCTAssertEqual(name, isKnown ? "acme" : nil)
      await h.sceneActive()
      XCTAssertEqual(h.server.lines.count, isKnown ? 0 : 1)
    }
    let h = harness(SlotLog())
    h.disk[.serverSettings] =
      #"{"fetched_at":"2026-12-25T11:59:00.000Z","config":{"username":"old","cache_seconds":3600}}"#
    await h.start()
    let name = await username(h)
    XCTAssertNil(name)
  }

  func testTheOwnerInTheFile() {
    var config = AdtoConfig(apiKey: "adto_pub_abc")
    // Made with Python's `hashlib`. The other AdTo SDKs write the same.
    XCTAssertEqual(SdkSettingsStore.owner(of: config), "36fd5fe13f24bad6")
    config.baseUrl = "http://localhost:3000/"
    XCTAssertEqual(SdkSettingsStore.owner(of: config), "94d18ce0566742f3")
  }

  /// The phone's clock was ahead when the file was written, and was set right.
  func testAFileFromTheFutureIsNotFresh() async {
    let h = harness(SlotLog())
    await h.start()
    await h.sceneActive()
    h.time.moveWallClock(byMs: -366 * 86_400_000)
    await h.relaunch()
    await h.start()
    await h.sceneActive()
    XCTAssertEqual(h.server.lines.count, 1)
    let name = await username(h)
    XCTAssertEqual(name, "acme")
    // Now its time is right.
    await h.relaunch()
    await h.start()
    await h.sceneActive()
    XCTAssertEqual(h.server.lines, [])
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
    XCTAssertFalse(store.isFresh(nowMs: 999), "written in the future")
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

  /// Not even prepared: nothing is read from the phone either.
  func testWhoAsksForTheSettingsWhileCollectionIsOffGetsNone() async throws {
    let h = harness(SlotLog())
    await h.start(AdtoConfig(apiKey: "k", enabled: false))
    let asked = h.call { [line = h.line] _ in
      let (name, latest) = await line.run {
        ($0.core.serverSettings.accountUsername(), $0.core.serverSettings.latest())
      }
      let answers = (await name(), await latest())
      return answers.0 == nil && answers.1 == nil
    }
    await h.settle()
    XCTAssertTrue(asked.isDone, "at once")
    let isNothing = try await asked.value()
    XCTAssertTrue(isNothing)
    XCTAssertEqual(h.device.reads, [])
    XCTAssertEqual(h.time.timersMs, [])
    XCTAssertEqual(h.server.lines, [])
  }

  /// An app that asks first gets what the account chose from the first report
  /// on, too. The app itself does not wait.
  func testAYesWaitsForTheSettings() async throws {
    let log = SlotLog()
    let h = harness(log)
    h.server.reply(to: Self.path, .wire("sdk-config", delayMs: 500))
    await h.start(AdtoConfig(apiKey: "k", enabled: false))
    await h.sceneActive()
    try await h.adto.setEnabled(true)
    let isEnabled = await h.adto.isEnabled()
    XCTAssertTrue(isEnabled)
    await h.advance(499)
    XCTAssertEqual(log.entries, ["linksReady"])
    // A second yes changes nothing.
    try await h.adto.setEnabled(true)
    await h.advance(1)
    XCTAssertEqual(log.entries, ["linksReady", "on yes"])
    let name = await username(h)
    XCTAssertEqual(name, "acme")
    XCTAssertEqual(h.server.lines.count, 1)
    // Now they are there, and the next yes starts in the same step.
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    XCTAssertEqual(log.entries, ["linksReady", "on yes", "off", "on yes"])
  }

  func testAYesDoesNotWaitForLong() async throws {
    let log = SlotLog()
    let h = harness(log)
    _ = h.server.holdAnswers(to: Self.path)
    await h.start(AdtoConfig(apiKey: "k", enabled: false))
    await h.sceneActive()
    try await h.adto.setEnabled(true)
    await h.advance(2_499)
    XCTAssertEqual(log.entries, ["linksReady"])
    await h.advance(1)
    XCTAssertEqual(log.entries, ["linksReady", "on yes"])
  }

  func testANoWhileAYesWaits() async throws {
    let log = SlotLog()
    let h = harness(log)
    let answers = h.server.holdAnswers(to: Self.path)
    await h.start(AdtoConfig(apiKey: "k", enabled: false))
    await h.sceneActive()
    try await h.adto.setEnabled(true)
    await h.settle()
    try await h.adto.setEnabled(false)
    answers.release()
    await h.advance(5_000)
    XCTAssertEqual(log.entries, ["linksReady", "off"])
    // Again, and this time a yes comes after it.
    h.server.reply(to: Self.path, .wire("sdk-config", delayMs: 100))
    try await h.adto.setEnabled(true)
    await h.settle()
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await h.advance(5_000)
    XCTAssertEqual(log.entries, ["linksReady", "off", "off", "on yes"])
  }

  /// The request had begun before the no. What it brings is not written down.
  func testNothingIsKeptFromAnAnswerAfterANo() async throws {
    let h = harness(SlotLog())
    let answers = h.server.holdAnswers(to: Self.path)
    await h.start()
    await h.sceneActive()
    let asked = h.call { [line = h.line] _ in
      let job = await line.run { $0.core.serverSettings.accountUsername() }
      return await job()
    }
    await h.settle()
    try await h.adto.setEnabled(false)
    h.disk.forgetOperations()
    answers.release()
    await h.settle()
    XCTAssertEqual(h.server.lines.count, 1)
    XCTAssertEqual(h.disk.operations, [])
    let early = try await asked.value()
    XCTAssertNil(early, "asked before the no")
    let name = await username(h)
    XCTAssertNil(name)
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
    XCTAssertEqual(log.entries.filter { $0 != "linksReady" }, ["off", "on yes"])
    XCTAssertEqual(log.entries.filter { $0 == "linksReady" }.count, 1)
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
    h.server.reply(to: Self.path, .json(#"{"app_id":"a","username":"other"}"#), .fails(.connection))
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
