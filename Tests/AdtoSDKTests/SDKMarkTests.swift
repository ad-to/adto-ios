import Darwin
import XCTest

@testable import AdtoSDK

/// An app with two AdTo SDKs. The first one leaves a mark that the second one finds.
final class SDKMarkTests: XCTestCase {
  private let h = Harness()

  private func problems() async -> [String] { await h.adto.diagnostics().startErrors }

  func testTheStartLeavesAMark() async {
    XCTAssertNil(h.process.mark.value)
    await h.start()
    XCTAssertEqual(h.process.mark.value, SDKVersion.identity)
    let problems = await problems()
    XCTAssertEqual(problems, [])
    XCTAssertEqual(h.log.warnings, [])
  }

  /// Both would write the same files. So this one says why, and then does nothing at
  /// all, whatever the app calls.
  func testAfterAnotherSDKThisOneDoesNotStart() async throws {
    let state = #"{"enabled":true,"customer_id":"c","install_id":"known-1"}"#
    h.disk[.sdkState] = state
    h.disk[.eventQueue] = #"{"type":"custom","event_name":"theirs","client_event_id":"1"}"# + "\n"
    _ = h.process.mark.leave("flutter_adto/1.6.0")
    await h.open()
    let problem =
      "AdTo was not initialized: another AdTo SDK (flutter_adto/1.6.0) has already started in this app. Keep only one."
    XCTAssertEqual(h.log.warnings, [problem], "once, also without debug logging")

    let link = URL(string: "https://demo.adto.app/spring")!
    let heard = h.listenForInstalls()
    let listener = LinkListener(h)
    h.adto.identify(customerId: "d")
    h.adto.trackEvent("a")
    h.adto.trackScreenView("s")
    h.adto.trackConversion(revenue: 1)
    h.adto.receive(link)
    let answers = h.call { adto in
      await adto.logout()
      await adto.flush()
      let links = [await adto.getInitialLink(), await adto.handleUrl(link)]
      let install = await adto.currentInstall
      let isEnabled = await adto.isEnabled()
      return links == [nil, nil] && install == nil && !isEnabled
    }
    let failing: [@Sendable (Adto) async throws -> Void] = [
      { try await $0.setEnabled(false) }, { try await $0.setEnabled(true) },
      { _ = try await $0.getAttributionData() },
      { _ = try await $0.createLink(AdtoLinkRequest(slug: "s")) },
    ]
    for call in failing {
      do {
        try await call(h.adto)
        XCTFail("it is not started")
      } catch {
        XCTAssertEqual(error as? AdtoError, .configuration("Adto is not initialized"))
      }
    }
    await h.becameActive()
    await h.advance(120_000)
    let isNothing = try await answers.value()
    XCTAssertTrue(isNothing)
    let diagnostics = await h.adto.diagnostics()
    XCTAssertEqual(diagnostics, AdtoDiagnostics(startErrors: [problem], warnings: []))
    XCTAssertEqual(
      h.log.warnings,
      [problem, "AdTo did not start, so its calls do nothing. startErrors in diagnostics() says why."])
    XCTAssertEqual(listener.slugs, [])
    XCTAssertEqual(heard.withLock { $0.count }, 0)
    XCTAssertEqual(h.disk.operations, [], "no file is touched")
    XCTAssertEqual(h.disk[.sdkState], state)
    XCTAssertEqual(h.server.lines, [])
    XCTAssertEqual(h.device.reads, [])
    XCTAssertEqual(h.process.mark.value, "flutter_adto/1.6.0")
  }

  func testItDoesNotTakeItselfForAnother() async {
    // This one did not start, so another SDK would still be the only one.
    await h.start(AdtoConfig(apiKey: ""))
    XCTAssertNil(h.process.mark.value)
    await h.start()
    await h.start()
    let problems = await problems()
    XCTAssertEqual(problems.count, 2, "the empty key and the second call")
    XCTAssertFalse(problems.contains { $0.contains("another") })
    await h.relaunch()
    await h.start()
    let later = await self.problems()
    let isEnabled = await h.adto.isEnabled()
    XCTAssertEqual(later, [])
    XCTAssertTrue(isEnabled)
  }

  func testAnSDKThatIsBuiltOnThisOneIsNoOther() async {
    // It can leave its mark before it starts this one, or leave it to this one.
    for isFirst in [false, true] {
      await h.relaunch()
      if isFirst { _ = h.process.mark.leave("wrapper_adto/2.0.0") }
      h.adto.initialize(Harness.config, wrapper: "wrapper_adto/2.0.0")
      let problems = await problems()
      let isEnabled = await h.adto.isEnabled()
      XCTAssertEqual(problems, [])
      XCTAssertTrue(isEnabled)
      XCTAssertEqual(h.process.mark.value, "wrapper_adto/2.0.0")
    }
  }

  func testTheRealMarkIsInTheEnvironment() {
    let before = getenv("ADTO_SDK").map { String(cString: $0) }
    defer { if let before { setenv("ADTO_SDK", before, 1) } else { unsetenv("ADTO_SDK") } }
    unsetenv("ADTO_SDK")
    XCTAssertEqual(EnvironmentMark().leave("a/1"), "a/1")
    XCTAssertEqual(getenv("ADTO_SDK").map { String(cString: $0) }, "a/1")
    XCTAssertEqual(EnvironmentMark().leave("b/2"), "a/1")
  }
}
