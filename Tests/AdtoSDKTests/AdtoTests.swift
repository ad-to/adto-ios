import Foundation
import XCTest

@testable import AdtoSDK

final class AdtoTests: XCTestCase {
  // MARK: - Before the start

  func testBeforeTheStartCallsDoNothingAndOneWarningIsPrinted() async throws {
    let log = SlotLog()
    let h = Harness(wiring: log.wiring)
    h.adto.trackEvent("early")
    h.adto.identify(customerId: "c")
    h.adto.receive(URL(string: "https://bob.adto.app/one")!)
    await h.adto.logout()
    await h.adto.flush()
    let first = await h.adto.getInitialLink()
    let handled = await h.adto.handleUrl(URL(string: "https://bob.adto.app/one")!)
    let isEnabled = await h.adto.isEnabled()
    XCTAssertNil(first)
    XCTAssertNil(handled)
    XCTAssertFalse(isEnabled)
    XCTAssertEqual(
      h.log.warnings, ["Call Adto.shared.initialize first. Until then the other calls do nothing."])

    await h.start()
    h.adto.trackEvent("late")
    await h.settle()
    XCTAssertEqual(log.entries, ["event late"])
  }

  func testCallsThatCanFailSayThatTheSDKWasNotStarted() async {
    let h = Harness()
    let calls: [@Sendable (Adto) async throws -> Void] = [
      { try await $0.setEnabled(false) },
      { _ = try await $0.getAttributionData() },
      { _ = try await $0.createLink(AdtoLinkRequest(slug: "s")) },
      { _ = try await $0.createReferralLink(customerId: "c") },
      { _ = try await $0.resolveLink(username: "bob", slug: "s") },
    ]
    for call in calls {
      do {
        try await call(h.adto)
        XCTFail("this call must fail before the start")
      } catch {
        XCTAssertEqual((error as? AdtoError)?.type, .configuration)
        XCTAssertEqual(error.localizedDescription, "Adto is not initialized")
      }
    }
  }

  // MARK: - The start

  func testASecondStartIsIgnored() async {
    let h = Harness()
    await h.start()
    var other = Harness.config
    other.apiKey = "another"
    await h.start(other)
    let key = await h.core { $0.config?.apiKey }
    XCTAssertEqual(key, Harness.config.apiKey)
    let diagnostics = await h.adto.diagnostics()
    XCTAssertEqual(diagnostics.startErrors.count, 1)
    XCTAssertFalse(diagnostics.isOK)
  }

  func testAnEmptyKeyIsAStartErrorAndARealKeyWorksAfterIt() async {
    let h = Harness()
    await h.start(AdtoConfig(apiKey: " \n"))
    var isEnabled = await h.adto.isEnabled()
    XCTAssertFalse(isEnabled)
    let diagnostics = await h.adto.diagnostics()
    let problem = "AdTo was not initialized: the API key is empty."
    XCTAssertEqual(diagnostics.startErrors, [problem])
    // `initialize` was called, so the app is not told to call it.
    h.adto.trackEvent("a")
    h.adto.trackEvent("b")
    XCTAssertEqual(
      h.log.warnings,
      [problem, "AdTo did not start, so its calls do nothing. startErrors in diagnostics() says why."])
    await h.start()
    isEnabled = await h.adto.isEnabled()
    XCTAssertTrue(isEnabled)
  }

  func testAnAddressWithoutTLSIsAStartErrorExceptOnTheDevelopersComputer() async {
    var config = Harness.config
    for url in [
      "http://api.adto.app", " HTTP://x.example.com/a", "http://localhost.example.com", "http://127.0.0.1@example.com",
      "http://192.168.1.2",
      // Not an address at all, or not of the web.
      "api.example.com", "localhost:8787", "//api.example.com", "http:/api.example.com", "http:api.example.com",
      "htp://api.example.com", "ftp://localhost",
    ] {
      let h = Harness()
      config.baseUrl = url
      await h.start(config)
      let isEnabled = await h.adto.isEnabled()
      XCTAssertFalse(isEnabled, url)
      let problem =
        "AdTo was not initialized: baseUrl must begin with https://, except for a server on your own computer."
      let diagnostics = await h.adto.diagnostics()
      XCTAssertEqual(diagnostics.startErrors, [problem], url)
      XCTAssertEqual(h.log.warnings, [problem], url)
      // A right address works after it.
      await h.start()
      let isStarted = await h.adto.isEnabled()
      XCTAssertTrue(isStarted, url)
    }
    for url in [
      "http://localhost:8787", "http://LOCALHOST", "http://127.0.0.1:8787/", "http://[::1]:8787",
      "https://x.example.com", "HTTPS://x.example.com", nil,
    ] {
      let h = Harness()
      config.baseUrl = url
      await h.start(config)
      let isEnabled = await h.adto.isEnabled()
      XCTAssertTrue(isEnabled, url ?? "AdTo's own")
    }
  }

  /// A key from a file. The server signs with the key alone.
  func testSpaceAroundTheKeyIsNotPartOfIt() async {
    let h = Harness()
    await h.start(AdtoConfig(apiKey: " adto_pub_abc\n"))
    let key = await h.core { $0.config?.apiKey }
    XCTAssertEqual(key, "adto_pub_abc")
  }

  /// As soon as the SDK counts as started, other threads put their calls into
  /// the queue. So the start must be in it by then.
  func testNoCallGetsIntoTheQueueBeforeTheStart() async {
    let log = SlotLog()
    let h = Harness(wiring: log.wiring)
    await h.settle()
    let overtook = Locked<Bool?>(nil)
    let posted = Answer<Void>()
    // Runs inside `initialize`, at the moment when it posts the start.
    h.jobs.onNextReady { [adto = h.adto] in
      let isThrough = DispatchSemaphore(value: 0)
      DispatchQueue.global().async {
        adto.trackEvent("from another thread")
        isThrough.signal()
        posted.give(())
      }
      let result = isThrough.wait(timeout: .now() + 0.3)
      overtook.withLock { $0 = result == .success }
    }
    h.adto.initialize(Harness.config)
    XCTAssertEqual(overtook.withLock { $0 }, false, "a call went on while the start was not yet in the queue")
    await posted.value()
    await h.settle()
    XCTAssertEqual(log.entries, ["event from another thread"])
  }

  func testDiagnosticsJoinTheStartErrorsAndTheWarnings() async throws {
    let log = SlotLog()
    let h = Harness(wiring: log.wiring)
    await h.start()
    await h.start()
    let call = h.call { await $0.diagnostics() }
    await h.settle()
    let diagnostics = try await call.value()
    XCTAssertEqual(diagnostics.startErrors.count, 1)
    XCTAssertEqual(diagnostics.warnings, ["a warning"])
  }

  func testNothingIsLoggedForDevelopersUnlessTheyAskForIt() async {
    let h = Harness()
    await h.start()
    h.line.seams.log.debug("one")
    XCTAssertEqual(h.log.debugLines, [])
    let loud = Harness()
    var config = Harness.config
    config.debugLogging = true
    await loud.start(config)
    loud.line.seams.log.debug("two")
    XCTAssertEqual(loud.log.debugLines, ["two"])
  }

  // MARK: - Screens and consent

  func testCollectionStartsWithTheFirstScreenOnly() async throws {
    let log = SlotLog()
    let h = Harness(wiring: log.wiring)
    await h.sceneActive()
    await h.start()
    await h.becameActive()
    XCTAssertEqual(log.entries, [])
    await h.sceneActive()
    await h.sceneActive()
    await h.becameActive()
    XCTAssertEqual(log.entries, ["on screen", "linksReady", "foreground"])
    log.empty()
    try await h.adto.setEnabled(true)
    XCTAssertEqual(log.entries, [], "it was on already")
    try await h.adto.setEnabled(false)
    h.adto.trackEvent("nobody sees this")
    try await h.adto.setEnabled(true)
    XCTAssertEqual(log.entries, ["off", "on yes"])
  }

  /// The state forgot the customer with the no, so there is nothing to do. The call
  /// still ends.
  func testALogoutUnderANoEndsAtOnce() async throws {
    let log = SlotLog()
    let h = Harness(wiring: log.wiring)
    await h.open()
    for enabled in [false, true] {
      try await h.adto.setEnabled(enabled)
      log.empty()
      let logout = h.call { await $0.logout() }
      await h.settle()
      XCTAssertTrue(logout.isDone)
      XCTAssertEqual(log.entries, enabled ? ["logout"] : [])
    }
  }

  func testAnAppThatStartsOffWaitsForAYes() async throws {
    let log = SlotLog()
    let h = Harness(wiring: log.wiring)
    await h.start(AdtoConfig(apiKey: "k", enabled: false))
    await h.sceneActive()
    XCTAssertEqual(log.entries, ["linksReady"])
    // Not asked yet is no no: the event waits for the answer.
    h.adto.trackEvent("kept")
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(log.entries, ["linksReady", "event kept", "on yes"])
  }

  // MARK: - Installs

  func testANewListenerFirstGetsTheCurrentInstall() async throws {
    let h = Harness()
    await h.start()
    var early = h.adto.installs.makeAsyncIterator()
    let none = await h.adto.currentInstall
    XCTAssertNil(none)
    let organic = AdtoInstall(matched: false, type: "organic")
    let better = AdtoInstall(matched: true, type: "non-organic")
    await h.core { $0.publish(organic) }
    // Added, but the line has not heard of it when the next answer comes.
    h.jobs.pause()
    var late = h.adto.installs.makeAsyncIterator()
    h.line.post { $0.core.publish(better) }
    h.jobs.resume()
    await h.settle()

    let got = [await early.next(), await early.next(), await late.next(), await late.next()]
    XCTAssertEqual(got, [organic, better, organic, better])
    let current = await h.adto.currentInstall
    XCTAssertEqual(current, better)
  }

  // MARK: - Listeners

  func testAListenerIsGoneWhenItsLoopEnds() async {
    let listeners = Listeners<Int>()
    let reader: Task<Int, Never>
    let id: Int
    do {
      let (added, stream) = listeners.add()
      id = added
      reader = Task {
        for await value in stream { return value }
        return 0
      }
    }
    XCTAssertTrue(listeners.contains(id))
    listeners.send(1)
    listeners.send(2)
    let value = await reader.value
    XCTAssertEqual(value, 1)
    for _ in 0..<1_000 where listeners.contains(id) { await Task.yield() }
    XCTAssertFalse(listeners.contains(id), "the loop has ended")

    // A cancelled one ends too, although the app still holds the stream.
    let (second, stream) = listeners.add()
    let waiting = Task { for await _ in stream {} }
    waiting.cancel()
    await waiting.value
    XCTAssertFalse(listeners.contains(second))
  }

  func testAStreamThatNobodyHoldsIsNoListener() {
    let listeners = Listeners<Int>()
    do { _ = listeners.add() }
    XCTAssertTrue(listeners.isEmpty)
    XCTAssertFalse(listeners.send(1, to: 1))
  }
}
