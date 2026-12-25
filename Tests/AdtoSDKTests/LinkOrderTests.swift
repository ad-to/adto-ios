import Foundation
import XCTest

@testable import AdtoSDK

/// Links against each other, against slow answers and against the user's choice.
final class LinkOrderTests: XCTestCase {
  private var h: Harness!

  /// An account with its own link domain, whose name the SDK does not know yet.
  private static let ownDomain: AdtoConfig = {
    var config = Harness.config
    config.linkDomains = ["links.acme.example"]
    return config
  }()
  private static let ownLink = URL(string: "https://links.acme.example/spring")!

  override func setUp() {
    h = Harness(wiring: .standIns)
  }

  // MARK: - One after the other

  func testListenersGetLinksInTheOrderOfTheirArrival() async {
    let details = h.holdDetails(of: "spring")
    let listener = LinkListener(h)
    await h.open(link: "spring")
    await h.receive("summer")
    XCTAssertEqual(h.reported("clicks"), ["spring", "summer"], "the reports do not wait")
    XCTAssertEqual(h.server.requests(to: "/api/v1/resolve/demo/summer").count, 1, "nor does the next question")
    XCTAssertEqual(listener.slugs, [])
    details.release()
    await h.settle()
    XCTAssertEqual(listener.slugs, ["spring", "summer"])
    XCTAssertTrue(listener.clicks.allSatisfy(\.isResolved))
  }

  func testALinkFromInsideTheAppWaitsForAnEarlierOne() async throws {
    await h.open(link: nil)
    let details = h.holdDetails(of: "slow")
    let listener = LinkListener(h)
    await h.receive("slow")
    let inApp = try await h.handleUrl("inapp").value()
    XCTAssertEqual(inApp?.slug, "inapp", "only the listener waits")
    XCTAssertEqual(listener.slugs, [])
    details.release()
    await h.settle()
    XCTAssertEqual(listener.slugs, ["slow", "inapp"])
  }

  func testASlowLinkFromInsideTheAppComesBeforeALaterOne() async {
    await h.open(link: nil)
    let details = h.holdDetails(of: "slow")
    let listener = LinkListener(h)
    let inApp = h.handleUrl("slow")
    await h.settle()
    await h.receive("fast")
    XCTAssertEqual(listener.slugs, [])
    details.release()
    await h.settle()
    XCTAssertTrue(inApp.isDone)
    XCTAssertEqual(listener.slugs, ["slow", "fast"])
  }

  func testEveryListenerGetsEveryLink() async {
    await h.open(link: nil)
    let (first, second, gone) = (LinkListener(h), LinkListener(h), LinkListener(h))
    await h.settle()
    gone.stop()
    await h.receive("spring")
    XCTAssertEqual([first.slugs, second.slugs, gone.slugs], [["spring"], ["spring"], []])
  }

  // MARK: - Twice

  /// A scene and SwiftUI can both hand over the link that opened the app.
  func testTheSameLinkFromTheSceneAndFromSwiftUIIsOne() async throws {
    let listener = LinkListener(h)
    h.adto.initialize(Harness.config)
    h.connect("spring")
    h.adto.receive(Harness.link("spring"))
    await h.sceneActive()
    XCTAssertEqual(listener.slugs, ["spring"])
    XCTAssertEqual(h.reported("clicks"), ["spring"])
    XCTAssertEqual(h.reported("app-opens"), ["spring"])
    let initial = try await h.initialLink().value()
    XCTAssertEqual(initial, listener.clicks.first)
  }

  /// What counts is when they came, not when the SDK got to them.
  func testLinksThatWaitedAreComparedByTheirArrival() async {
    let listener = LinkListener(h)
    await h.start()
    await h.receive("spring")
    await h.advance(10_001)
    await h.receive("spring")
    await h.advance(1_000)
    await h.receive("spring")
    await h.sceneActive()
    XCTAssertEqual(listener.slugs, ["spring", "spring"])
    XCTAssertEqual(h.reported("clicks"), ["spring", "spring"])
  }

  func testARepeatInsideTheAppGetsTheFirstAnswer() async throws {
    await h.open(link: nil)
    let details = h.holdDetails(of: "spring")
    let (first, second) = (h.handleUrl("spring"), h.handleUrl("spring"))
    await h.settle()
    XCTAssertFalse(second.isDone)
    details.release()
    let clicks = [try await first.value(), try await second.value()]
    XCTAssertEqual(clicks[0]?.isResolved, true)
    XCTAssertEqual(clicks[0], clicks[1])
    XCTAssertEqual(h.reported("app-opens"), ["spring"])
    XCTAssertEqual(h.reported("clicks"), [], "it was tapped inside the app")
  }

  // MARK: - Slow work

  func testALinkIsDeliveredWithoutDetailsAfterFourSeconds() async {
    _ = h.holdDetails(of: "spring")
    let listener = LinkListener(h)
    await h.open(link: "spring")
    await h.advance(3_999)
    XCTAssertEqual(listener.slugs, [])
    await h.advance(1)
    XCTAssertEqual(listener.slugs, ["spring"])
    XCTAssertEqual(listener.clicks.first?.isResolved, false)
  }

  func testAReportThatHangsHoldsNoLink() async {
    _ = h.server.holdAnswers(to: "/api/v1/clicks")
    _ = h.server.holdAnswers(to: "/api/v1/app-opens")
    let listener = LinkListener(h)
    await h.open(link: "spring")
    await h.receive("summer")
    XCTAssertEqual(listener.slugs, ["spring", "summer"])
  }

  /// Whatever the reports do: they can also ignore how long the app waits.
  func testAQuestionThatNeverEndsHoldsNoLink() async throws {
    for end in ["time", "no"] {
      let reports = StuckReports()
      h = Harness(wiring: reports.wiring)
      let listener = LinkListener(h)
      await h.open(link: "spring")
      XCTAssertEqual(listener.slugs, [])
      if end == "no" { try await h.adto.setEnabled(false) } else { await h.advance(4_000) }
      await h.settle()
      XCTAssertEqual(listener.slugs, ["spring"], end)
    }
  }

  /// An event that follows a link names it, also when both come in one breath.
  func testALinkIsReportedInTheStepInWhichItComes() async {
    await h.open(link: nil)
    let url = Harness.link("spring").absoluteString
    let open = await h.core { core in
      core.receive(url)
      return core.state.lastOpen
    }
    XCTAssertEqual(open?.slug, "spring")
  }

  // MARK: - The account's own domain

  func testTheAccountAndTheDetailsShareFourSeconds() async {
    h.server.reply(to: "/api/v1/sdk-config", .fails(.connection))
    await h.start(Self.ownDomain)
    await h.sceneActive()
    h.server.reply(to: "/api/v1/sdk-config", .wire("sdk-config", delayMs: 1_000))
    _ = h.server.holdAnswers(to: "/api/v1/resolve/acme/spring")
    let listener = LinkListener(h)
    h.adto.receive(Self.ownLink)
    await h.advance(1_000)
    XCTAssertEqual(h.server.requests(to: "/api/v1/resolve/acme/spring").count, 1)
    XCTAssertEqual(h.reported("clicks"), ["spring"])
    await h.advance(2_999)
    XCTAssertEqual(listener.slugs, [])
    await h.advance(1)
    XCTAssertEqual(listener.clicks.map(\.username), ["acme"])
    XCTAssertEqual(listener.clicks.map(\.isResolved), [false])
  }

  func testALinkOfAnUnknownAccountStillCounts() async {
    h.server.reply(to: "/api/v1/sdk-config", .fails(.connection))
    let listener = LinkListener(h)
    await h.start(Self.ownDomain)
    h.adto.receive(Self.ownLink)
    await h.sceneActive()
    XCTAssertEqual(h.reported("clicks"), ["spring"])
    XCTAssertEqual(h.reported("app-opens"), ["spring"])
    XCTAssertFalse(h.server.lines.contains { $0.contains("/resolve/") })
    XCTAssertEqual(listener.clicks.map(\.username), [""])
  }

  func testAParkedLinkGetsItsAccountBeforeItIsReported() async throws {
    let listener = LinkListener(h)
    await h.start(Self.ownDomain, enabled: false)
    h.adto.receive(Self.ownLink)
    h.adto.receive(Harness.link("summer"))
    await h.sceneActive()
    XCTAssertEqual(listener.slugs, ["spring", "summer"])
    // The settings are later than the 2.5 seconds that a yes waits for them.
    h.server.reply(to: "/api/v1/sdk-config", .wire("sdk-config", delayMs: 3_000))
    try await h.adto.setEnabled(true)
    await h.advance(2_999)
    XCTAssertEqual(h.reported("clicks"), [])
    await h.advance(1)
    XCTAssertEqual(h.reported("clicks"), ["spring", "summer"], "in their order")
    XCTAssertEqual(listener.slugs, ["spring", "summer"], "and not delivered again")
  }

  /// The parked link waits for its account longer than the yes for the settings. The
  /// later ones wait with it.
  func testLinksAfterAYesAreReportedAfterTheParkedOnes() async throws {
    for answer in [FakeServer.Reply.wire("sdk-config", delayMs: 3_000), .fails(.connection)] {
      h = Harness(wiring: .standIns)
      let listener = LinkListener(h)
      await h.start(Self.ownDomain, enabled: false)
      h.adto.receive(Self.ownLink)
      await h.sceneActive()
      let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
      h.server.reply(to: "/api/v1/sdk-config", answer)
      try await h.adto.setEnabled(true)
      h.adto.receive(Harness.link("summer"))
      await h.advance(2_500)
      XCTAssertEqual(h.reported("clicks"), [])
      await h.receive("autumn")
      let inApp = h.handleUrl("winter")
      await h.settle()
      XCTAssertEqual(h.reported("clicks") + h.reported("app-opens"), [])
      XCTAssertEqual(listener.slugs, ["spring"])
      // The account comes, or nobody waits for it any longer.
      if answer.failure == nil { settings.release() }
      await h.advance(1_500)
      XCTAssertEqual(h.reported("clicks"), ["spring", "summer", "autumn"])
      XCTAssertEqual(h.reported("app-opens"), ["spring", "summer", "autumn", "winter"])
      XCTAssertEqual(listener.slugs, ["spring", "summer", "autumn", "winter"])
      XCTAssertTrue(inApp.isDone)
      let open = await h.core { $0.state.lastOpen?.slug }
      XCTAssertEqual(open, "winter")
      await h.receive("later")
      XCTAssertEqual(listener.slugs.last, "later", "nothing waits any more")
    }
  }

  func testANoLetsTheLinksGoThatWaitForParkedOnes() async throws {
    for thenYes in [false, true] {
      h = Harness(wiring: .standIns)
      let listener = LinkListener(h)
      await h.start(Self.ownDomain, enabled: false)
      h.adto.receive(Self.ownLink)
      await h.sceneActive()
      _ = h.server.holdAnswers(to: "/api/v1/sdk-config")
      try await h.adto.setEnabled(true)
      await h.advance(2_500)
      await h.receive("summer")
      XCTAssertEqual(listener.slugs, ["spring"])
      await h.core { core in
        _ = core.setEnabled(false)
        if thenYes { _ = core.setEnabled(true) }
      }
      await h.settle()
      XCTAssertEqual(listener.slugs, ["spring", "summer"], "at once")
      await h.advance(10_000)
      await h.receive("autumn")
      XCTAssertEqual(listener.slugs, ["spring", "summer", "autumn"])
      XCTAssertEqual(h.reported("clicks"), thenYes ? ["autumn"] : [])
    }
  }

  func testAReportNamesTheAccount() async throws {
    let reports = StuckReports()
    h = Harness(wiring: reports.wiring)
    await h.start(Self.ownDomain, enabled: false)
    h.adto.receive(Self.ownLink)
    await h.sceneActive()
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(reports.names, [LinkName(username: "acme", slug: "spring")])
    // Collection that starts once more has nothing left to report.
    await h.core { $0.slots.links.collectionOn(.reread) }
    await h.settle()
    XCTAssertEqual(reports.names.count, 1)
  }

  // MARK: - A no

  /// At each moment of a link's way: the app gets the link, and no report leaves
  /// after the no, also when a yes follows at once.
  func testANoAtEveryMoment() async throws {
    let clicks = "/api/v1/clicks"
    for answers in [[false], [false, true], [false, true, true]] {
      for steps in 0..<60 {
        h = Harness(wiring: .standIns)
        let listener = LinkListener(h)
        await h.start(Self.ownDomain)
        await h.sceneActive()
        h.jobs.pause()
        h.adto.receive(Harness.link("spring"))
        let isOver = (0..<steps).contains { _ in !h.jobs.step() }
        let sentAtTheNo = Locked(0)
        h.line.post { [server = h.server] line in
          for answer in answers { _ = line.core.setEnabled(answer) }
          sentAtTheNo.withLock { $0 = server.requests.count }
        }
        h.jobs.resume()
        await h.advance(10_000)
        let place = "\(answers) after \(steps) steps"
        let late = h.server.requests.dropFirst(sentAtTheNo.withLock { $0 }).map(\.line)
        XCTAssertFalse(
          late.contains { $0.hasSuffix("clicks") || $0.hasSuffix("opens") || $0.contains("resolve") }, place)
        XCTAssertLessThanOrEqual(h.server.requests(to: clicks).count, 1, place)
        XCTAssertEqual(listener.slugs, ["spring"], place)
        let open = await h.core { $0.state.lastOpen }
        XCTAssertNil(open, place)
        if isOver { break }
        XCTAssertLessThan(steps, 59, "the work never ended")
      }
    }
  }

  func testANoWhileTheAccountIsLookedUp() async throws {
    for thenYes in [false, true] {
      h = Harness(wiring: .standIns)
      h.server.reply(to: "/api/v1/sdk-config", .fails(.connection))
      await h.start(Self.ownDomain)
      await h.sceneActive()
      h.server.reply(to: "/api/v1/sdk-config", .wire("sdk-config", delayMs: 1_000))
      let listener = LinkListener(h)
      h.adto.receive(Self.ownLink)
      await h.settle()
      XCTAssertEqual(listener.slugs, [])
      // In one step, so that the link hears of the no only after the yes.
      await h.core { core in
        _ = core.setEnabled(false)
        if thenYes { _ = core.setEnabled(true) }
      }
      await h.settle()
      XCTAssertEqual(listener.slugs, ["spring"], "at once")
      await h.advance(10_000)
      XCTAssertEqual(h.reported("clicks") + h.reported("app-opens"), [])
      XCTAssertFalse(h.server.lines.contains { $0.contains("/resolve/") })
      let open = await h.core { $0.state.lastOpen }
      XCTAssertNil(open)
    }
  }

  func testANoWhileTheDetailsAreAskedFor() async throws {
    let details = h.holdDetails(of: "spring")
    let listener = LinkListener(h)
    await h.open(link: "spring")
    try await h.adto.setEnabled(false)
    await h.settle()
    XCTAssertEqual(listener.slugs, ["spring"], "it does not wait any longer")
    XCTAssertEqual(listener.clicks.first?.isResolved, false)
    details.release()
    await h.settle()
    XCTAssertEqual(listener.slugs, ["spring"])
  }

  func testANoWhileParkedLinksWaitForTheirAccount() async throws {
    await h.start(Self.ownDomain, enabled: false)
    h.adto.receive(Self.ownLink)
    await h.sceneActive()
    _ = h.server.holdAnswers(to: "/api/v1/sdk-config")
    try await h.adto.setEnabled(true)
    await h.advance(2_600)
    await h.core { core in
      _ = core.setEnabled(false)
      _ = core.setEnabled(true)
    }
    await h.advance(10_000)
    XCTAssertEqual(h.reported("clicks"), [])
    let open = await h.core { $0.state.lastOpen }
    XCTAssertNil(open)
  }

  // MARK: - Links before the choice

  func testANoDropsWhatWaitedAndLaterLinksToo() async throws {
    let listener = LinkListener(h)
    await h.open(link: "spring", enabled: false)
    try await h.adto.setEnabled(false)
    _ = try await h.handleUrl("summer").value()
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.reported("clicks") + h.reported("app-opens"), [])
    XCTAssertEqual(listener.slugs, ["spring", "summer"])
  }

  func testTwoYesesReportAParkedLinkOnce() async throws {
    await h.open(link: "spring", enabled: false)
    h.jobs.pause()
    let yeses = (0..<2).map { _ in h.call { try await $0.setEnabled(true) } }
    h.jobs.resume()
    for yes in yeses { try await yes.value() }
    await h.settle()
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.reported("clicks"), ["spring"])
    XCTAssertEqual(h.reported("app-opens"), ["spring"])
  }

  /// As at the first screen a link waits for the settings: they name the account's
  /// own domains, and before them the server is not asked where a link leads.
  func testALinkBetweenAYesAndTheSettings() async throws {
    for yeses in 1...2 {
      h = Harness(wiring: .standIns)
      let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
      let listener = LinkListener(h)
      await h.open(link: "parked", enabled: false)
      try await h.adto.setEnabled(true)
      // Only the settings know that this domain is the account's.
      h.adto.receive(URL(string: "https://go.acme.app/spring")!)
      if yeses == 2 { try await h.adto.setEnabled(true) }
      let inApp = h.handleUrl("summer")
      await h.settle()
      XCTAssertEqual(listener.slugs, ["parked"])
      XCTAssertFalse(inApp.isDone)
      XCTAssertEqual(h.server.lines, ["GET /api/v1/sdk-config"])
      settings.release()
      await h.settle()
      XCTAssertEqual(listener.slugs, ["parked", "spring", "summer"])
      XCTAssertEqual(listener.clicks.map(\.isResolved), [false, true, true])
      XCTAssertEqual(listener.clicks.map(\.username), ["demo", "acme", "demo"])
      XCTAssertTrue(inApp.isDone)
      XCTAssertEqual(h.reported("clicks"), ["parked", "spring"])
      XCTAssertEqual(h.reported("app-opens"), ["parked", "spring", "summer"])
    }
  }

  func testALinkAfterAYesWaitsNoLongerThanTheYes() async throws {
    _ = h.server.holdAnswers(to: "/api/v1/sdk-config")
    let listener = LinkListener(h)
    await h.open(link: nil, enabled: false)
    try await h.adto.setEnabled(true)
    await h.receive("spring")
    await h.advance(2_499)
    XCTAssertEqual(listener.slugs, [])
    await h.advance(1)
    XCTAssertEqual(listener.slugs, ["spring"])
    XCTAssertEqual(h.reported("clicks"), ["spring"])
  }

  func testANoBetweenAYesAndTheSettings() async throws {
    let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
    let listener = LinkListener(h)
    await h.open(link: nil, enabled: false)
    try await h.adto.setEnabled(true)
    await h.receive("spring")
    let inApp = h.handleUrl("autumn")
    await h.settle()
    // The no and the next yes in one step: the no itself lets the links go.
    await h.core { core in
      _ = core.setEnabled(false)
      _ = core.setEnabled(true)
    }
    await h.settle()
    XCTAssertEqual(listener.slugs, ["spring", "autumn"], "at once")
    XCTAssertTrue(inApp.isDone)
    XCTAssertEqual(listener.clicks.map(\.isResolved), [false, false])
    await h.receive("summer")
    settings.release()
    await h.settle()
    XCTAssertEqual(listener.slugs, ["spring", "autumn", "summer"])
    XCTAssertEqual(h.reported("clicks"), ["summer"])
    XCTAssertEqual(h.reported("app-opens"), ["summer"])
  }

  func testTheTenNewestLinksWaitForAYes() async throws {
    await h.open(link: nil, enabled: false)
    for number in 1...12 { await h.receive("link\(number)") }
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.reported("clicks"), (3...12).map { "link\($0)" })
  }

  func testLinksThatWaitForAYesDieWithTheProcess() async throws {
    await h.open(link: "spring", enabled: false)
    await h.relaunch()
    await h.open(link: nil, enabled: false)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.reported("clicks"), [])
  }

  /// Nobody knows whether there is a no in the file.
  func testLinksWhileTheChoiceCannotBeRead() async {
    h.disk[.sdkState] = #"{"enabled":true}"#
    h.disk.failReads(of: .sdkState)
    let listener = LinkListener(h)
    await h.open(link: "spring")
    XCTAssertEqual(listener.slugs, ["spring"])
    h.disk.failReads(of: .sdkState, false)
    await h.becameActive()
    XCTAssertEqual(h.reported("clicks"), [])
    await h.receive("summer")
    XCTAssertEqual(h.reported("clicks"), ["summer"])
    XCTAssertEqual(listener.slugs, ["spring", "summer"])
  }
}

/// Reports whose questions end only when nobody waits any more.
private final class StuckReports: LinkReports, Sendable {
  private let reported = Locked([LinkName]())
  var names: [LinkName] { reported.withLock { $0 } }
  var wiring: Wiring {
    Wiring { [self] in Slots(links: LinkPipeline($0, reports: self), telemetry: Telemetry($0)) }
  }

  func report(_ link: NamedLink, generation: Int) { reported.withLock { $0.append(link.name) } }
  func resolution(of name: LinkName, timeoutMs: Int64, generation: Int) -> Job<AdtoLinkResolution?> {
    { await firstAnswer { _ in } }
  }
}
