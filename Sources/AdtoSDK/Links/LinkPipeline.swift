/// Takes each link from its arrival to the app: is it an AdTo link, did it come
/// twice, may it be reported, where does it lead.
///
/// The app gets every AdTo link, whatever the user said about collection. Only the
/// reports depend on that.
final class LinkPipeline: LinkSlot {
  /// How long the app waits for a link while the server is asked about it.
  static let lookUpMs: Int64 = 4_000
  /// How long after the first screen a link still counts as the one that started
  /// the app. SwiftUI tells an app that was started without a link nothing.
  static let launchWaitMs: Int64 = 1_500
  /// The oldest ones make room.
  static let maxParked = 10
  /// The same for links that nothing can be done with yet.
  static let maxEarly = 50

  private struct Entered {
    var link: LinkArrival
    /// By `Clock.monoMs`, which the user can't change.
    var atMs: Int64
    /// Who called `handleUrl`.
    var answer: Answer<AdtoLinkClick>?
  }

  private enum Launch {
    case unknown
    /// The link with this number, which has not been looked at yet.
    case entered(Int)
    /// Nil: the app was not started by an AdTo link.
    case known(OpenedLink?)
  }

  private unowned let core: Core
  let reports: any LinkReports
  private let delivery: LinkDelivery

  private var isReady = false
  /// Links that came before `linksReady`, or between a yes and `collectionOn`.
  private var early: [Entered] = []
  private var launch = Launch.unknown
  /// Who asked for the launch link before it was known.
  private var launchAskers: [Answer<AdtoLinkClick>] = []
  private var deduper = LinkDeduper()
  /// The links that `deduper` still remembers, for who gets one of them again.
  private var recent: [String: (link: OpenedLink, atMs: Int64)] = [:]
  /// The links that the server is asked about, by their arrival number.
  private var asked: [Int: OpenedLink] = [:]
  /// Links that came before the user's choice. A yes reports them, a no does not.
  private var parked: [NamedLink] = []
  /// Parked links wait for the account's name before they are reported. Later links
  /// wait for them, so that every link is reported in its order.
  private var isReportingParked = false

  init(_ core: Core, reports: any LinkReports) {
    self.core = core
    self.reports = reports
    delivery = LinkDelivery(listeners: core.line.linkListeners, clock: core.seams.clock)
  }

  // MARK: - Links come in

  func arrive(_ link: LinkArrival) {
    if case .unknown = launch { launch = .entered(link.number) }
    enter(link, nil)
  }

  func handleUrl(_ link: LinkArrival, _ answer: Answer<AdtoLinkClick>) {
    enter(link, answer)
  }

  private func enter(_ link: LinkArrival, _ answer: Answer<AdtoLinkClick>?) {
    early.append(Entered(link: link, atMs: core.seams.clock.monoMs(), answer: answer))
    openEarly()
    if early.count > Self.maxEarly { drop(early.removeFirst()) }
  }

  /// Whoever waits for the link still gets an answer.
  private func drop(_ entered: Entered) {
    if case .entered(entered.link.number) = launch { setLaunch(nil) }
    entered.answer?.give(nil)
  }

  /// Opens the links that wait, unless there is still something to wait for. After
  /// a yes that is the settings: they name the account's own link domains, and
  /// before them nothing may be reported or asked. Then it is the parked links.
  private func openEarly() {
    guard isReady, !isReportingParked, core.isCollecting || !core.isEnabled else { return }
    let links = early
    early = []
    for link in links { open(link) }
  }

  func linksReady() {
    isReady = true
    openEarly()
    guard case .unknown = launch else { return }
    let nowMs = core.seams.clock.monoMs()
    let leftMs = (core.screenShownAtMs ?? nowMs) + Self.launchWaitMs - nowMs
    guard leftMs > 0 else { return endLaunch() }
    _ = core.after(leftMs) { $0.linkPipeline?.endLaunch() }
  }

  private func open(_ entered: Entered) {
    let arrival = entered.link
    let link = openedLink(for: entered)
    if case .entered(arrival.number) = launch { setLaunch(link) }
    guard let link else {
      core.seams.log.debug("An address that is no AdTo link was ignored")
      entered.answer?.give(nil)
      return
    }
    guard let answer = entered.answer else { return }
    link.whenKnown { [delivery] click in
      delivery.pass(arrival.number)
      answer.give(click)
    }
  }

  /// Nil when it is no AdTo link, or one that nobody may see. For a repeat the link
  /// that came first.
  private func openedLink(for entered: Entered) -> OpenedLink? {
    let url = entered.link.url
    guard let parts = UrlParts(url), !LinkFilter.isSensitive(parts), let name = core.urlParser.name(parts) else {
      return nil
    }
    recent = recent.filter { entered.atMs - $0.value.atMs <= LinkDeduper.windowMs }
    if !deduper.isNew(url, nowMs: entered.atMs), let first = recent[url] { return first.link }
    let link = OpenedLink(NamedLink(arrival: entered.link, name: name))
    recent[url] = (link, entered.atMs)
    delivery.add(link)
    lookUp(link)
    return link
  }

  // MARK: - The link that started the app

  func sceneConnected() {
    endLaunch()
  }

  /// No link that comes from now on can have started the app.
  private func endLaunch() {
    if case .unknown = launch { setLaunch(nil) }
  }

  private func setLaunch(_ link: OpenedLink?) {
    launch = .known(link)
    let askers = launchAskers
    launchAskers = []
    for asker in askers { initialLink(asker) }
  }

  func initialLink(_ answer: Answer<AdtoLinkClick>) {
    guard case .known(let link) = launch else { return launchAskers.append(answer) }
    guard let link else {
      answer.give(nil)
      return
    }
    link.whenKnown { [delivery] click in
      // A caller that was cancelled does not have the link. It stays for a listener.
      if answer.give(click) { delivery.read(link.link.arrival.number) }
    }
  }

  func listenerAdded(_ id: Listeners<AdtoLinkClick>.ID) {
    delivery.listenerAdded(id)
  }

  // MARK: - What the server is told and asked

  private func lookUp(_ link: OpenedLink) {
    let number = link.link.arrival.number
    guard core.isCollecting, number > core.discardReportsThrough else {
      if !core.isDenied, number > core.discardReportsThrough { park(link.link) }
      return finish(link, nil)
    }
    asked[number] = link
    let generation = core.generation
    let endMs = core.seams.clock.monoMs() + Self.lookUpMs
    guard link.link.name.username.isEmpty else { return report(link, generation: generation, endMs: endMs) }
    withAccount { pipeline, username in
      guard let link = pipeline.asked[number] else { return }
      link.link.name.username = username
      pipeline.report(link, generation: generation, endMs: endMs)
    }
  }

  private func report(_ link: OpenedLink, generation: Int, endMs: Int64) {
    guard core.canSend(generation) else { return finish(link, nil) }
    let name = link.link.name
    reports.report(link.link, generation: generation)
    let leftMs = endMs - core.seams.clock.monoMs()
    guard !name.username.isEmpty, leftMs > 0 else { return finish(link, nil) }
    let number = link.link.arrival.number
    let resolution = reports.resolution(of: name, timeoutMs: leftMs, generation: generation)
    core.start { line in
      let resolution = await line.seams.within(leftMs) { await line.read(generation: generation, resolution) }
      await line.run { line in
        guard let pipeline = line.linkPipeline, let link = pipeline.asked[number] else { return }
        pipeline.finish(link, resolution)
      }
    }
  }

  private func finish(_ link: OpenedLink, _ resolution: AdtoLinkResolution?) {
    let (arrival, name) = (link.link.arrival, link.link.name)
    asked[arrival.number] = nil
    delivery.ready(
      link,
      AdtoLinkClick(
        originalUrl: arrival.url, slug: name.slug, username: name.username,
        receivedAt: IsoTime.date(ms: arrival.receivedAtMs), linkResolution: resolution,
        inApp: arrival.source == .inApp))
  }

  /// A link of the account's own domain does not say whose it is. Asks for the
  /// account, which can take a moment, and goes on without it when nobody knows. A
  /// no ends that wait, so consent can have changed when `next` runs.
  private func withAccount(_ next: @escaping @Sendable (LinkPipeline, String) -> Void) {
    let account = core.serverSettings.accountUsername()
    core.start { line in
      let username = await account() ?? ""
      await line.run { line in
        if let pipeline = line.linkPipeline { next(pipeline, username) }
      }
    }
  }

  // MARK: - Consent

  private func park(_ link: NamedLink) {
    parked.append(link)
    parked.removeFirst(max(0, parked.count - Self.maxParked))
  }

  func collectionOn(_ cause: CollectionCause) {
    reportParked()
    openEarly()
  }

  /// The app has the parked links already, so they are only reported.
  private func reportParked() {
    let links = parked
    parked = []
    let generation = core.generation
    guard links.contains(where: \.name.username.isEmpty) else {
      return reportParked(links, account: "", generation: generation)
    }
    // All of them wait, so that they are reported in their order.
    isReportingParked = true
    withAccount { pipeline, account in
      // A no has let the later links go already.
      guard pipeline.core.canSend(generation) else { return }
      pipeline.reportParked(links, account: account, generation: generation)
      pipeline.isReportingParked = false
      pipeline.openEarly()
    }
  }

  private func reportParked(_ links: [NamedLink], account: String, generation: Int) {
    for var link in links {
      if link.name.username.isEmpty { link.name.username = account }
      reports.report(link, generation: generation)
    }
  }

  func collectionOff() {
    parked = []
    isReportingParked = false
    // The app does not wait for settings that are not coming.
    openEarly()
  }
}

extension AdtoLine {
  /// For jobs, which can't hold it.
  fileprivate var linkPipeline: LinkPipeline? { core.slots.links as? LinkPipeline }
}
