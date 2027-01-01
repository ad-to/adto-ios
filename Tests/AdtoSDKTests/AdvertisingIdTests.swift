import Foundation
import XCTest

@testable import AdtoSDK

/// The advertising id of the app's provider: when it is asked for, and what of it goes with the
/// registration of the install. The values on the wire are those of the Flutter SDK's own tests.
final class AdvertisingIdTests: XCTestCase {
  /// A provider that counts its calls. It answers after `hold`, when there is one.
  private final class Provider: Sendable {
    private let state: Locked<(calls: Int, answer: Result<AdtoAdvertisingId?, any Error>)>
    let hold: Hold?

    init(_ answer: AdtoAdvertisingId?, hold: Hold? = nil) {
      state = Locked((0, .success(answer)))
      self.hold = hold
    }

    init(failing error: any Error) {
      state = Locked((0, .failure(error)))
      hold = nil
    }

    var calls: Int { state.withLock { $0.calls } }
    func answer(_ answer: AdtoAdvertisingId?) { state.withLock { $0.answer = .success(answer) } }

    var config: AdtoConfig {
      var config = Harness.config
      config.debugLogging = true
      config.advertisingIdProvider = { [self] in
        state.withLock { $0.calls += 1 }
        await hold?.wait()
        return try state.withLock { $0.answer }.get()
      }
      return config
    }
  }

  private struct Failure: Error, CustomStringConvertible {
    var description: String { AdvertisingIdTests.id }
  }

  private static let id = "IDFA-1"
  private static let allowed = AdtoAdvertisingId(id: id)

  /// One new install on an empty phone.
  private func open(_ config: AdtoConfig) async -> Harness {
    let h = Harness()
    await h.start(config)
    await h.sceneActive()
    return h
  }

  /// The only request that registers the install.
  private func body(_ h: Harness, file: StaticString = #filePath, line: UInt = #line) throws -> JsonObject {
    XCTAssertEqual(h.server.installs.count, 1, file: file, line: line)
    return try XCTUnwrap(h.server.installs.first, file: file, line: line)
  }

  private func check(
    _ body: JsonObject, id: String?, limited: Bool?, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(body["ad_id"], Json(id), file: file, line: line)
    XCTAssertEqual(body["ad_tracking_limited"], Json(limited), file: file, line: line)
  }

  /// Without what is new in every install.
  private func comparable(_ body: JsonObject) -> JsonObject {
    var body = body
    body["install_attempt_id"] = nil
    return body
  }

  // MARK: - What is sent

  func testAnAllowedIDGoesWithTheInstall() async throws {
    let provider = Provider(Self.allowed)
    check(try body(await open(provider.config)), id: "IDFA-1", limited: false)
    XCTAssertEqual(provider.calls, 1)
  }

  func testALimitedIDSendsTheFlagAndNoID() async throws {
    for answer in [AdtoAdvertisingId(limited: true), AdtoAdvertisingId(id: Self.id, limited: true)] {
      check(try body(await open(Provider(answer).config)), id: nil, limited: true)
    }
  }

  /// An app's own provider can pass on what iOS gives without the permission.
  func testAnIDThatIsNoneCountsAsLimited() async throws {
    for none in ["00000000-0000-0000-0000-000000000000", "", "  ", " 00000000-0000-0000-0000-000000000000\n"] {
      check(try body(await open(Provider(AdtoAdvertisingId(id: none)).config)), id: nil, limited: true)
    }
  }

  func testSpaceAroundTheIDIsNotSent() async throws {
    check(try body(await open(Provider(AdtoAdvertisingId(id: " IDFA-1\n")).config)), id: "IDFA-1", limited: false)
  }

  func testAProviderThatKnowsNothingSendsNothing() async throws {
    check(try body(await open(Provider(nil).config)), id: nil, limited: nil)
  }

  func testAFailureIsNoID() async throws {
    let provider = Provider(failing: Failure())
    check(try body(await open(provider.config)), id: nil, limited: nil)
    XCTAssertEqual(provider.calls, 1)
  }

  func testTheTwoFieldsAreAllThatAProviderAdds() async throws {
    let without = comparable(try body(await open(Harness.config)))
    XCTAssertNil(without["ad_id"])
    XCTAssertNil(without["ad_tracking_limited"])
    var with = comparable(try body(await open(Provider(Self.allowed).config)))
    with["ad_id"] = nil
    with["ad_tracking_limited"] = nil
    XCTAssertEqual(with, without)
  }

  // MARK: - What the app collects

  func testAListWithoutTheIDNeverAsksTheProvider() async throws {
    let provider = Provider(Self.allowed)
    for list: Set<AdtoCollection> in [[], [.deviceTier, .pasteboard, .appleSearchAdsToken]] {
      var config = provider.config
      config.collect = list
      check(try body(await open(config)), id: nil, limited: nil)
    }
    XCTAssertEqual(provider.calls, 0)
  }

  func testAListWithTheID() async throws {
    var config = Provider(Self.allowed).config
    config.collect = [.adId]
    let body = try body(await open(config))
    check(body, id: Self.id, limited: false)
    XCTAssertNil(body["device_id"], "the list is exact")
  }

  func testTheListAloneReadsNothing() async throws {
    var config = Harness.config
    config.collect = [.adId]
    check(try body(await open(config)), id: nil, limited: nil)
  }

  // MARK: - Time

  func testASlowProviderHoldsTheInstallForItsLimitOnly() async throws {
    let hold = Hold()
    let provider = Provider(Self.allowed, hold: hold)
    let h = Harness()
    h.saveSettings()
    await h.start(provider.config)
    await h.sceneActive()
    XCTAssertEqual(provider.calls, 1)
    await h.advance(1_499)
    XCTAssertEqual(h.server.installs.count, 0)
    await h.advance(1)
    check(try body(h), id: nil, limited: nil)
    hold.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 1, "a late id is not sent")
  }

  func testAnIDWithinTheLimitIsSent() async throws {
    let hold = Hold()
    let h = Harness()
    h.saveSettings()
    await h.start(Provider(Self.allowed, hold: hold).config)
    await h.sceneActive()
    await h.advance(1_000)
    hold.release()
    await h.settle()
    check(try body(h), id: Self.id, limited: false)
  }

  /// The user can have answered the question in between.
  func testALaterTryAsksTheProviderAgain() async throws {
    let provider = Provider(AdtoAdvertisingId(limited: true))
    let h = Harness()
    h.server.reply(to: FakeServer.installs, .error(503, "down"), .error(503, "down"), .wire("install-verdict-organic"))
    await h.start(provider.config)
    await h.sceneActive()
    await h.advance(1_000)
    XCTAssertEqual(h.server.installs.count, 2)
    XCTAssertEqual(provider.calls, 1, "the second request belongs to the same try")
    provider.answer(Self.allowed)
    await h.advance(30_000)
    XCTAssertEqual(h.server.installs.count, 3)
    check(try XCTUnwrap(h.server.installs.last), id: Self.id, limited: false)
    XCTAssertEqual(provider.calls, 2)
  }

  func testARegisteredInstallAsksNoMore() async throws {
    let provider = Provider(AdtoAdvertisingId(limited: true))
    let h = await open(provider.config)
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    provider.answer(Self.allowed)
    await h.relaunch()
    await h.start(provider.config)
    await h.sceneActive()
    XCTAssertEqual(provider.calls, 1)
    XCTAssertFalse(h.server.requests.contains { $0.body?.text.contains(Self.id) == true })
  }

  // MARK: - Consent

  func testNothingIsReadBeforeAYes() async throws {
    let provider = Provider(Self.allowed)
    var config = provider.config
    config.enabled = false
    let h = await open(config)
    await h.advance(60_000)
    XCTAssertEqual(provider.calls, 0)
    XCTAssertEqual(h.server.installs.count, 0)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(provider.calls, 1)
    check(try body(h), id: Self.id, limited: false)
  }

  func testANoDuringTheReadSendsNothing() async throws {
    let hold = Hold()
    let provider = Provider(Self.allowed, hold: hold)
    let h = await open(provider.config)
    XCTAssertEqual(provider.calls, 1)
    try await h.adto.setEnabled(false)
    hold.release()
    await h.advance(60_000)
    XCTAssertEqual(h.server.installs.count, 0)
    XCTAssertEqual(provider.calls, 1)
    await h.relaunch()
    await h.start(provider.config)
    await h.sceneActive()
    XCTAssertEqual(provider.calls, 1, "the no is saved")
    XCTAssertEqual(h.server.installs.count, 0)
  }

  /// The no comes after each step of the start in turn, so also between the begin of a try and
  /// its reads.
  func testTheProviderIsNeverAskedAfterANo() async throws {
    var askedBefore = 0
    for steps in 0..<200 {
      let h = Harness()
      h.saveSettings()
      let isOff = Locked(false)
      let calls = Locked((before: 0, after: 0))
      var config = Harness.config
      config.advertisingIdProvider = {
        let isLate = isOff.withLock { $0 }
        calls.withLock { if isLate { $0.after += 1 } else { $0.before += 1 } }
        return Self.allowed
      }
      await h.start(config)
      h.jobs.pause()
      h.starts.sceneActive()
      var isOver = false
      for _ in 0..<steps where !h.jobs.step() { isOver = true }
      h.line.post { line in
        _ = line.core.setEnabled(false)
        isOff.withLock { $0 = true }
      }
      h.jobs.resume()
      await h.settle()
      XCTAssertEqual(calls.withLock { $0.after }, 0, "after \(steps) steps")
      askedBefore += calls.withLock { $0.before }
      if isOver {
        XCTAssertGreaterThan(askedBefore, 0)
        XCTAssertLessThan(askedBefore, steps, "some places are before the read")
        return
      }
    }
    XCTFail("the start never ended")
  }

  // MARK: - Where it must not be

  func testTheIDIsInNoLogAndInNoFile() async throws {
    for provider in [Provider(Self.allowed), Provider(failing: Failure())] {
      let h = await open(provider.config)
      XCTAssertEqual(provider.calls, 1)
      XCTAssertFalse(h.log.debugLines.isEmpty)
      for line in h.log.debugLines + h.log.warnings { XCTAssertFalse(line.contains(Self.id), line) }
      for file in StateFile.allCases { XCTAssertFalse(h.disk[file]?.contains(Self.id) == true, "\(file)") }
    }
  }
}
