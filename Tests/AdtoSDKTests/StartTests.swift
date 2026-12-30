import Foundation
import XCTest

@testable import AdtoSDK

/// How the app can start: by its user, in the background, late, or while the phone
/// is still locked.
final class StartTests: XCTestCase {
  private static let registered = #"{"enabled":true,"install_id":"kept"}"#
  private static let oldEvent = #"{"type":"custom","event_name":"old_event","client_event_id":"old-1"}"# + "\n"
  private static let link = URL(string: "https://demo.adto.app/spring")!

  private var log: SlotLog!
  private var h: Harness!

  override func setUp() {
    log = SlotLog()
    h = Harness(wiring: .standIns)
  }

  // MARK: - Who is told about the screen

  func testTheObserversAreThereWhenTheStartReturns() async {
    XCTAssertEqual(h.starts.observers, 0)
    h.jobs.pause()
    h.adto.initialize(Harness.config)
    XCTAssertEqual(h.starts.observers, 1, "without waiting for the line")
    XCTAssertEqual(h.starts.thread, ObjectIdentifier(Thread.current))
    // The start is before this in the queue, although nothing has run yet.
    h.starts.sceneActive()
    h.jobs.resume()
    await h.settle()
    let hasShownScreen = await h.core { $0.hasShownScreen }
    XCTAssertTrue(hasShownScreen)
  }

  func testAStartThatIsRefusedOrIsTheSecondOneAddsNoObservers() async {
    h.adto.initialize(AdtoConfig(apiKey: ""))
    XCTAssertEqual(h.starts.observers, 0)
    h.adto.initialize(Harness.config)
    h.adto.initialize(Harness.config)
    XCTAssertEqual(h.starts.observers, 1)
  }

  // MARK: - Without a screen

  func testAStartInTheBackgroundSendsNothingForANewInstall() async {
    await h.start()
    h.adto.receive(Self.link)
    h.adto.trackEvent("kept")
    await h.becameActive()
    await h.advance(120_000)
    let flush = h.call { await $0.flush() }
    await h.settle()
    XCTAssertTrue(flush.isDone)
    XCTAssertEqual(h.server.lines, [])
    XCTAssertEqual(h.disk.events.map { $0["event_name"] }, [.string("kept")])

    await h.sceneActive()
    XCTAssertEqual(h.server.lines.first, "GET /api/v1/sdk-config")
    XCTAssertEqual(h.server.requests(to: "/api/v1/app-installs").count, 1)
    XCTAssertEqual(h.server.requests(to: "/api/v1/app-opens").count, 1)
    XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 1)
  }

  func testAStartInTheBackgroundSendsTheEventsOfARegisteredInstall() async {
    h.disk[.sdkState] = Self.registered
    h.disk[.eventQueue] = Self.oldEvent
    await h.start()
    h.adto.receive(Self.link)
    await h.advance(120_000)
    XCTAssertEqual(h.server.lines, ["POST /api/v1/events"])
    h.adto.trackEvent("later")
    await h.advance(30_000)
    XCTAssertEqual(h.server.lines, ["POST /api/v1/events", "POST /api/v1/events"])
  }

  /// The question whether the install is registered takes a moment. A no in it
  /// counts, and so does a screen.
  func testTheAnswerAboutTheInstallComesLate() async throws {
    for event in ["no", "screen"] {
      let hold = Hold()
      h = Harness(wiring: slowInstall(hold))
      h.disk[.eventQueue] = Self.oldEvent
      await h.start()
      XCTAssertEqual(hold.waiting, 1)
      if event == "no" { try await h.adto.setEnabled(false) } else { await h.sceneActive() }
      let sent = h.server.requests(to: "/api/v1/events").count
      hold.release()
      await h.advance(20_000)
      let isStarted = await h.core { $0.queue.isStarted }
      XCTAssertEqual(isStarted, event == "screen")
      XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, sent, event)
      XCTAssertEqual(sent, event == "no" ? 0 : 1)
    }
  }

  /// The same while the first screen waits for the settings: only those start the
  /// events now.
  func testTheAnswerAboutTheInstallComesWhileTheSettingsAreAwaited() async {
    let hold = Hold()
    h = Harness(wiring: slowInstall(hold))
    h.disk[.eventQueue] = Self.oldEvent
    let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
    await h.open()
    hold.release()
    await h.settle()
    XCTAssertEqual(h.server.lines, ["GET /api/v1/sdk-config"])
    settings.release()
    await h.settle()
    XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 1)
  }

  private func slowInstall(_ hold: Hold) -> Wiring {
    Wiring { core in
      Slots(
        install: SlowInstall(hold), links: LinkPipeline(core, reports: StandInLinkReports(core)),
        telemetry: Telemetry(core))
    }
  }

  func testAYesBeforeTheScreenWaitsForIt() async throws {
    h = Harness(wiring: log.wiring)
    await h.start(enabled: false)
    try await h.adto.setEnabled(true)
    await h.advance(60_000)
    XCTAssertEqual(log.entries, [])
    XCTAssertEqual(h.server.lines, [])
    XCTAssertEqual(h.disk[.sdkState], #"{"enabled":true}"#)
    await h.sceneActive()
    XCTAssertEqual(log.entries, ["on screen", "linksReady"], "one start, not two")
  }

  func testAYesThatFailedStartsOnceAtTheScreen() async {
    h = Harness(wiring: log.wiring)
    h.disk[.sdkState] = #"{"enabled":false}"#
    h.disk.failReads(of: .sdkState)
    h.disk.failDeletes(of: .eventQueue)
    await h.start()
    let error = await h.core { core -> AdtoError? in
      if case .failure(let error) = core.setEnabled(true) { return error }
      return nil
    }
    XCTAssertEqual(error?.message, "Could not clear queued events")
    h.disk.failReads(of: .sdkState, false)
    h.disk.failDeletes(of: .eventQueue, false)
    await h.sceneActive()
    XCTAssertEqual(log.entries, ["on screen", "linksReady"], "one start, not two")
  }

  /// Also when the server knows the install. The yes is only saved, and the first
  /// screen starts the rest.
  func testAYesBeforeTheScreenSendsNothingForARegisteredInstallEither() async throws {
    for before in ["waiting for a yes", "a no in this process", "a saved no", "a damaged file"] {
      h = Harness(wiring: .standIns)
      switch before {
      case "waiting for a yes": h.disk[.sdkState] = #"{"install_id":"kept"}"#
      case "a saved no": h.disk[.sdkState] = #"{"enabled":false,"install_id":"kept"}"#
      case "a damaged file": h.disk[.sdkState] = "{"
      default: h.disk[.sdkState] = Self.registered
      }
      await h.start(enabled: before != "waiting for a yes")
      if before == "a no in this process" { try await h.adto.setEnabled(false) }
      try await h.adto.setEnabled(true)
      h.adto.trackEvent("after_yes")
      _ = h.call { await $0.flush() }
      await h.advance(120_000)
      XCTAssertEqual(h.server.lines, [], before)
      XCTAssertEqual(h.disk[.sdkState]?.contains(#""enabled":true"#), true, before)
      XCTAssertEqual(h.disk.events.map { $0["event_name"] }, [.string("after_yes")], before)
      await h.sceneActive()
      XCTAssertEqual(h.server.lines.first, "GET /api/v1/sdk-config", before)
      XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 1, before)
    }
  }

  // MARK: - The screen

  func testTheScreenStartsEverythingOnceAlsoWithSeveralWindows() async {
    h = Harness(wiring: log.wiring)
    await h.start()
    for _ in 0..<3 { await h.sceneActive() }
    XCTAssertEqual(log.entries, ["on screen", "linksReady"])
    XCTAssertEqual(h.server.requests(to: "/api/v1/sdk-config").count, 1)
  }

  func testTheTimeOfTheFirstScreenStays() async {
    await h.start()
    await h.advance(1_000)
    let before = await h.core { $0.screenShownAtMs }
    XCTAssertNil(before)
    let shownAtMs = h.time.monoMs()
    await h.sceneActive()
    await h.advance(1_000)
    await h.sceneActive()
    let after = await h.core { $0.screenShownAtMs }
    XCTAssertEqual(after, shownAtMs)
  }

  func testWithCollectionOffOnlyLinksStart() async {
    h = Harness(wiring: log.wiring)
    h.disk[.sdkState] = #"{"enabled":false}"#
    await h.start()
    h.adto.receive(Self.link)
    await h.sceneActive()
    XCTAssertEqual(log.entries, ["link 1 https://demo.adto.app/spring", "linksReady"])
    XCTAssertEqual(h.server.lines, [])
  }

  /// The settings can take 2.5 seconds. The queue, the install and the links wait
  /// for them, and nothing that comes in meanwhile is lost.
  func testNothingIsReportedBeforeTheSettingsAreThere() async {
    let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
    await h.start()
    h.adto.trackEvent("early")
    await h.sceneActive()
    h.adto.receive(Self.link)
    for number in 0..<25 { h.adto.trackEvent("during \(number)") }
    await h.becameActive()
    await h.settle()
    XCTAssertEqual(h.server.lines, ["GET /api/v1/sdk-config"])
    settings.release()
    await h.settle()
    XCTAssertEqual(h.server.lines.dropFirst().first, "POST /api/v1/app-installs")
    XCTAssertEqual(h.server.requests(to: "/api/v1/app-opens").count, 1)
    XCTAssertEqual(h.disk.events, [])
  }

  func testAYesFollowsTheSameRule() async throws {
    await h.open(enabled: false)
    let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
    try await h.adto.setEnabled(true)
    let isOn = await h.adto.isEnabled()
    XCTAssertTrue(isOn)
    for number in 0..<25 { h.adto.trackEvent("during \(number)") }
    let flush = h.call { await $0.flush() }
    await h.settle()
    XCTAssertTrue(flush.isDone)
    XCTAssertEqual(h.server.lines, ["GET /api/v1/sdk-config"])
    settings.release()
    await h.settle()
    XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, 1)
    XCTAssertEqual(h.disk.events, [])
  }

  /// Without this the events of the first launch would never name the install.
  func testEventsOfTheFirstLaunchCarryTheInstall() async throws {
    let answer = h.server.holdAnswers(to: "/api/v1/app-installs")
    await h.start()
    h.adto.trackEvent("first")
    await h.sceneActive()
    XCTAssertEqual(h.server.lines, ["GET /api/v1/sdk-config", "POST /api/v1/app-installs"])
    answer.release()
    await h.settle()
    let sent = try XCTUnwrap(h.server.requests(to: "/api/v1/events").first?.body)
    let id = await h.core { $0.state.installID }
    XCTAssertNotNil(id)
    XCTAssertEqual(sent.object?["install_id"], Json(id))
  }

  // MARK: - What an earlier launch could not find out

  /// Neither at a yes, nor in the launch that registers the install: what comes
  /// late there goes with that.
  func testTheLateSignalsComeWithALaterLaunchAfterItsScreen() async throws {
    let claims = CountingClaims()
    h = Harness(
      wiring: Wiring { core in
        Slots(install: StandInInstall(core), claims: claims.slot(), telemetry: Telemetry(core))
      })
    let answer = h.server.holdAnswers(to: "/api/v1/app-installs")
    await h.open()
    answer.release()
    await h.settle()
    XCTAssertEqual(claims.count, 0, "this launch registered the install")

    await h.relaunch()
    await h.start()
    XCTAssertEqual(claims.count, 0, "no screen yet")
    await h.sceneActive()
    XCTAssertEqual(claims.count, 1)
    try await h.adto.setEnabled(false)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(claims.count, 1, "the user has not opened the app again")

    // An install that fails: what an earlier launch left is still open.
    await h.relaunch()
    h.disk[.sdkState] = nil
    h.server.reply(to: "/api/v1/app-installs", .error(500, "down"))
    let failed = h.server.holdAnswers(to: "/api/v1/app-installs")
    await h.open()
    XCTAssertEqual(claims.count, 1, "it waits for the try")
    failed.release()
    await h.settle()
    XCTAssertEqual(claims.count, 2)

    // A no while the install is on its way.
    await h.relaunch()
    h.disk[.sdkState] = nil
    let second = h.server.holdAnswers(to: "/api/v1/app-installs")
    await h.open()
    try await h.adto.setEnabled(false)
    second.release()
    await h.settle()
    XCTAssertEqual(claims.count, 2)
  }

  // MARK: - Before the phone is unlocked

  /// iOS can start the app after a restart of the phone, when nobody has unlocked
  /// it and no file can be read.
  func testAStartBeforeTheFirstUnlock() async {
    for saved in [true, false] {
      h.disk[.sdkState] = saved ? Self.registered : #"{"enabled":false,"install_id":"kept"}"#
      h.disk[.eventQueue] = Self.oldEvent
      for file in StateFile.allCases { h.disk.failReads(of: file) }
      await h.start()
      await h.advance(60_000)
      XCTAssertEqual(h.server.lines, [])
      XCTAssertEqual(h.disk[.eventQueue], Self.oldEvent)
      // The user unlocks the phone and opens the app, in the same process.
      for file in StateFile.allCases { h.disk.failReads(of: file, false) }
      await h.sceneActive()
      let isOn = await h.adto.isEnabled()
      XCTAssertEqual(isOn, saved)
      XCTAssertEqual(h.server.requests(to: "/api/v1/events").count, saved ? 1 : 0)
      XCTAssertEqual(h.disk.events, [])
      await h.relaunch()
    }
  }

  /// The same with the slots told what to do: a return is a full start.
  func testAReturnThatCanReadTheYesStartsEverything() async {
    h = Harness(wiring: log.wiring)
    h.disk[.sdkState] = Self.registered
    h.disk.failReads(of: .sdkState)
    await h.open()
    await h.becameActive()
    XCTAssertEqual(log.entries, ["linksReady"])
    h.disk.failReads(of: .sdkState, false)
    log.empty()
    await h.becameActive()
    XCTAssertEqual(h.server.lines, ["GET /api/v1/sdk-config"], "the settings come first, as at any start")
    XCTAssertEqual(log.entries, ["on reread"])
  }

  /// iOS tells of a return right after the first screen too, while the settings
  /// are awaited.
  func testTheInstallHearsOfAReturnOnlyWhileTheSDKCollects() async throws {
    h = Harness(wiring: log.wiring)
    let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
    await h.open()
    await h.becameActive()
    XCTAssertEqual(log.entries, [], "it has not started yet")
    settings.release()
    await h.settle()
    log.empty()
    await h.becameActive()
    XCTAssertEqual(log.entries, ["foreground"])

    try await h.adto.setEnabled(false)
    log.empty()
    await h.becameActive()
    XCTAssertEqual(log.entries, [], "after a no")

    await h.relaunch()
    h.disk[.serverSettings] = nil
    let again = h.server.holdAnswers(to: "/api/v1/sdk-config")
    await h.open()
    await h.becameActive()
    XCTAssertEqual(log.entries, ["linksReady"], "under a saved no")
    log.empty()
    try await h.adto.setEnabled(true)
    await h.becameActive()
    XCTAssertEqual(log.entries, [], "a yes that waits for the settings")
    again.release()
    await h.settle()
    XCTAssertEqual(log.entries, ["on yes"])
  }

  func testAReturnBeforeTheScreenIsNone() async {
    h.disk[.sdkState] = Self.registered
    h.disk.failReads(of: .sdkState)
    await h.start()
    h.disk.forgetOperations()
    await h.becameActive()
    XCTAssertEqual(h.disk.operations, [])
  }

  // MARK: - Listeners that come early

  func testTheLinkPartHearsOfEveryListener() async {
    h = Harness(wiring: log.wiring)
    let beforeTheStart = h.adto.linkClicks
    await h.start()
    let beforeTheScreen = h.adto.linkClicks
    await h.settle()
    XCTAssertEqual(log.entries.map { String($0.prefix(8)) }, ["listener", "listener"])
    XCTAssertNotEqual(log.entries.first, log.entries.last)
    withExtendedLifetime((beforeTheStart, beforeTheScreen)) {}
  }

  // MARK: - Calls before the choice is known

  /// The start is the first command, so no other call can see the time before the
  /// choice was read.
  func testNoCallIsFasterThanTheSavedChoice() async {
    h.disk[.sdkState] = #"{"enabled":false}"#
    h.jobs.pause()
    h.adto.initialize(Harness.config)
    h.adto.trackEvent("nobody sees this")
    let isEnabled = h.call { await $0.isEnabled() }
    h.jobs.resume()
    await h.settle()
    let isOn = try? await isEnabled.value()
    XCTAssertEqual(isOn, false)
    XCTAssertEqual(h.disk.events, [])
  }

  // MARK: - Another SDK in front of this one

  func testAWrapperNamesItself() async {
    h.adto.initialize(Harness.config, wrapper: "wrapper_adto/2.0.0")
    await h.sceneActive()
    XCTAssertEqual(Set(h.server.requests.map { $0.headers["x-adto-sdk"] }), ["wrapper_adto/2.0.0"])
    XCTAssertEqual(Set(h.server.requests.map { $0.headers["user-agent"]?.hasPrefix("adto-ios/") }), [true])

    await h.relaunch()
    await h.open()
    h.adto.trackEvent("later")
    await h.advance(30_000)
    XCTAssertEqual(Set(h.server.requests.map { $0.headers["x-adto-sdk"] }), [SDKVersion.identity])
  }
}

/// Needs a moment to say whether the install is registered.
private final class SlowInstall: InstallSlot {
  private let hold: Hold
  init(_ hold: Hold) { self.hold = hold }

  func collectionOn(_ cause: CollectionCause) {}
  func collectionOff() {}
  func foreground() {}
  var installID: String? { nil }
  var registeredThisProcess: Bool { false }
  func registeredBefore() -> Job<Bool> {
    { [hold] in
      await hold.wait()
      return true
    }
  }
  func retry(force: Bool) {}
  func recover(_ refusedID: String) {}
  func beforeEvents(generation: Int) -> Job<Void> { {} }
}

private final class CountingClaims: Sendable {
  private let state = Locked(0)
  var count: Int { state.withLock { $0 } }
  func slot() -> any ClaimsSlot { Slot(self) }

  private final class Slot: ClaimsSlot {
    let counter: CountingClaims
    init(_ counter: CountingClaims) { self.counter = counter }
    func signals(isRecovery: Bool, isFirstTry: Bool, generation: Int) -> Job<InstallSignals> { { InstallSignals() } }
    func afterRegistered(_ install: AdtoInstall, generation: Int) {}
    func lateClaimAtStart(generation: Int) { counter.state.withLock { $0 += 1 } }
    func collectionOff() {}
  }
}
