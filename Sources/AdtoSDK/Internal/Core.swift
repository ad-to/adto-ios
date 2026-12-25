/// All state of the SDK. It lives inside `AdtoLine` and is touched only there,
/// so it needs no locks: this class is not `Sendable`, and the compiler keeps it
/// on the line.
///
/// So far it holds the consent choice in memory only, and nothing tells it that
/// a screen was shown.
final class Core {
  unowned let line: AdtoLine
  let seams: Seams
  private let wiring: Wiring
  private(set) lazy var slots = wiring.slots(self)
  let serverClock: ServerClock
  private(set) lazy var serverSettings = ServerSettings(core: self)

  /// Nil until the app has started the SDK.
  private(set) var config: AdtoConfig?
  private var startErrors: [String] = []
  private(set) var hasShownScreen = false

  init(line: AdtoLine, wiring: Wiring) {
    self.line = line
    self.wiring = wiring
    seams = line.seams
    serverClock = ServerClock(clock: line.seams.clock)
  }

  // MARK: - Start

  /// Loads what is needed and sends nothing.
  func start(_ config: AdtoConfig) {
    self.config = config
    seams.log.setDebug(config.debugLogging)
    serverSettings.load(config)
  }

  /// A problem of the start that the app should know about.
  func note(startError: String) {
    startErrors.append(startError)
  }

  /// The user sees the app for the first time in this process.
  func screenShown() {
    guard config != nil, !hasShownScreen else { return }
    hasShownScreen = true
    guard isEnabled else { return slots.links.linksReady() }
    collectWithSettings(.screen) { $0.slots.links.linksReady() }
  }

  /// The app came back to the screen.
  func foreground() {
    guard hasShownScreen else { return }
    slots.install.foreground()
  }

  /// The settings come first, so that what the account chose holds from the
  /// first report on. A no while this waits stops it, and a yes after that no
  /// starts it again by itself. `next` runs in any case.
  ///
  /// Meanwhile `isEnabled` is already true, and links, events and `foreground`
  /// already come in. A slot starts to report at `collectionOn`, not before.
  private func collectWithSettings(_ cause: CollectionCause, then next: @escaping @Sendable (Core) -> Void = { _ in }) {
    let generation = generation
    serverSettings.refresh { core in
      if core.canSend(generation) { core.collectionOn(cause) }
      next(core)
    }
  }

  private func collectionOn(_ cause: CollectionCause) {
    slots.install.collectionOn(cause)
    slots.links.collectionOn(cause)
  }

  // MARK: - Consent

  /// Goes up at every opt-out. Work that started under an older one may not send.
  private(set) var generation = 0
  /// What the app chose. Until then the config decides.
  private var choice: Bool?

  var isEnabled: Bool {
    guard let config else { return false }
    return choice ?? config.enabled
  }

  /// The user said no, so nothing is kept for later either.
  var isDenied: Bool { choice == false }

  /// Whether a job that started in `generation` may still send.
  func canSend(_ generation: Int) -> Bool {
    isEnabled && generation == self.generation
  }

  /// One command, so no other call can see half of it.
  func setEnabled(_ enabled: Bool) -> Result<Void, AdtoError> {
    guard enabled else {
      turnOff()
      return .success(())
    }
    let wasEnabled = isEnabled
    if isDenied { discardReportsThrough = linkArrivals }
    choice = true
    if !wasEnabled, hasShownScreen { collectWithSettings(.yes) }
    return .success(())
  }

  private func turnOff() {
    discardReportsThrough = linkArrivals
    generation += 1
    for permit in permits.values { permit.revoke() }
    permits = [:]
    choice = false
    slots.install.collectionOff()
    slots.claims.collectionOff()
    slots.links.collectionOff()
    slots.telemetry.collectionOff()
  }

  // MARK: - Send permits

  private var permits: [ObjectIdentifier: SendPermit] = [:]

  /// The right to start one request, or nil when this work may no longer send.
  /// Ask for it in the same step on the line that builds the request, and give
  /// it back with `finished`.
  func permit(for generation: Int) -> SendPermit? {
    guard canSend(generation) else { return nil }
    let permit = SendPermit()
    permits[ObjectIdentifier(permit)] = permit
    return permit
  }

  func finished(_ permit: SendPermit) {
    permits[ObjectIdentifier(permit)] = nil
  }

  var openPermits: Int { permits.count }

  // MARK: - Work beside the line

  /// Starts work that waits. It holds the line, not this object.
  func start(_ job: @escaping @Sendable (AdtoLine) async -> Void) {
    let line = line
    seams.jobs.start { await job(line) }
  }

  /// Runs a command after `delayMs`. Once `cancel` was called on the line the
  /// command does not run, also when its time was up already and it was waiting
  /// in the queue.
  func after(_ delayMs: Int64, _ command: @escaping AdtoLine.Command) -> any Cancellable {
    let isCancelled = Locked(false)
    let timer = seams.scheduler.after(delayMs) { [weak line] in
      line?.post { line in
        if !isCancelled.withLock({ $0 }) { command(line) }
      }
    }
    return LineTimer(timer: timer, isCancelled: isCancelled)
  }

  private struct LineTimer: Cancellable {
    let timer: any Cancellable
    let isCancelled: Locked<Bool>

    func cancel() {
      isCancelled.withLock { $0 = true }
      timer.cancel()
    }
  }

  // MARK: - Links

  /// How many links have entered. The newest has this number.
  private(set) var linkArrivals = 0
  /// Links up to this number are never reported: they came before a no, or
  /// while nobody knew whether there was one.
  private(set) var discardReportsThrough = 0

  /// The number is given here, before anything waits, so a link keeps its place
  /// however long the ones before it take.
  private func arrival(of url: String, _ source: LinkSource) -> LinkArrival {
    linkArrivals += 1
    return LinkArrival(
      url: url, source: source, number: linkArrivals, receivedAtMs: seams.clock.wallMs(), generation: generation)
  }

  func receive(_ url: String) {
    slots.links.arrive(arrival(of: url, .system))
  }

  /// - Parameter url: the link that the scene was opened with, if there is one.
  func sceneConnected(_ url: String?) {
    if let url { receive(url) }
    slots.links.sceneConnected()
  }

  func handleUrl(_ url: String, _ answer: Answer<AdtoLinkClick>) {
    slots.links.handleUrl(arrival(of: url, .inApp), answer)
  }

  // MARK: - Customer and events

  func identify(_ user: AdtoUser) {
    guard !isDenied else { return }
    slots.telemetry.identify(user)
  }

  func trackEvent(_ name: String, data: [String: AdtoValue]) {
    guard !isDenied else { return }
    slots.telemetry.trackEvent(name, data: data)
  }

  func trackConversion(_ conversion: AdtoConversion) {
    guard !isDenied else { return }
    slots.telemetry.trackConversion(conversion)
  }

  func trackScreenView(_ name: String, params: [String: AdtoValue]) {
    guard !isDenied else { return }
    slots.telemetry.trackScreenView(name, params: params)
  }

  /// Answers when what is queued was sent. There is no queue yet.
  func flush(_ done: Answer<Void>) {
    done.give(())
  }

  // MARK: - The install

  /// The server's last answer about this install in this process.
  private(set) var lastInstall: AdtoInstall?
  private var readyInstallListeners: [Listeners<AdtoInstall>.ID] = []

  /// A new listener first gets the current answer.
  func installListenerAdded(_ id: Listeners<AdtoInstall>.ID) {
    guard line.installListeners.contains(id) else { return }
    if let lastInstall { line.installListeners.send(lastInstall, to: id) }
    readyInstallListeners.append(id)
  }

  /// Keeps the answer and passes it on. A listener whose command still waits in
  /// the queue gets it there, so no listener gets it twice.
  func publish(_ install: AdtoInstall) {
    lastInstall = install
    readyInstallListeners.removeAll { !line.installListeners.send(install, to: $0) }
  }

  // MARK: - Diagnostics

  func diagnostics(_ answer: Answer<AdtoDiagnostics>) {
    let startErrors = startErrors
    guard config != nil else {
      answer.give(AdtoDiagnostics(startErrors: startErrors, warnings: []))
      return
    }
    let found = Answer<AdtoDiagnostics>()
    slots.insight.diagnostics(found)
    start { _ in
      let warnings = await found.value()?.warnings ?? []
      answer.give(AdtoDiagnostics(startErrors: startErrors, warnings: warnings))
    }
  }
}
