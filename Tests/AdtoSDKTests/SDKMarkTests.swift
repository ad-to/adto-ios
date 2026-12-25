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

  /// The app has to be told. What this SDK does for it stays the same.
  func testAnotherSDKThatWasFirstIsAStartError() async {
    _ = h.process.mark.leave("flutter_adto/1.6.0")
    await h.open()
    let problem =
      "Another AdTo SDK (flutter_adto/1.6.0) runs in this app too. Keep only one, or installs and events go wrong."
    let problems = await problems()
    XCTAssertEqual(problems, [problem])
    XCTAssertEqual(h.log.warnings, [problem], "also without debug logging")
    XCTAssertEqual(h.process.mark.value, "flutter_adto/1.6.0")
    XCTAssertEqual(h.server.installs.count, 1)
  }

  func testItDoesNotTakeItselfForAnother() async {
    // This one did not start, so another SDK would still be the only one.
    await h.start(AdtoConfig(apiKey: ""))
    XCTAssertNil(h.process.mark.value)
    await h.start()
    await h.start()
    let problems = await problems()
    XCTAssertEqual(problems.count, 2, "the empty key and the second call")
    XCTAssertFalse(problems.contains { $0.contains("Another") })
    await h.relaunch()
    await h.start()
    let later = await self.problems()
    XCTAssertEqual(later, [])
  }

  func testAnSDKThatIsBuiltOnThisOneIsNoOther() async {
    // It can leave its mark before it starts this one, or leave it to this one.
    for isFirst in [false, true] {
      await h.relaunch()
      if isFirst { _ = h.process.mark.leave("wrapper_adto/2.0.0") }
      h.adto.initialize(Harness.config, wrapper: "wrapper_adto/2.0.0")
      let problems = await problems()
      XCTAssertEqual(problems, [])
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
