import Foundation

/// All state of the SDK. It lives inside `AdtoLine` and is touched only there,
/// so it needs no locks: this class is not `Sendable`, and the compiler keeps it
/// on the line.
///
/// The parts behind the slots use `state`, `device` and `queue` for what they
/// share, and `record` for events.
final class Core {
  unowned let line: AdtoLine
  let seams: Seams
  private let wiring: Wiring
  private(set) lazy var slots = wiring.slots(self)
  let serverClock: ServerClock
  let state: SdkStateStore
  private(set) lazy var serverSettings = ServerSettings(core: self)
  private(set) lazy var device = DeviceValues(core: self)
  private(set) lazy var queue = EventQueue(core: self)

  /// Nil until the app has started the SDK.
  private(set) var config: AdtoConfig?
  /// How the SDK names itself to the server.
  private(set) var identity = SDKVersion.identity
  /// In every event of this process.
  let sessionID = UUID().uuidString.lowercased()
  private var startErrors: [String] = []
  /// When the user saw the app for the first time in this process, by
  /// `Clock.monoMs`.
  private(set) var screenShownAtMs: Int64?
  var hasShownScreen: Bool { screenShownAtMs != nil }

  init(line: AdtoLine, wiring: Wiring) {
    self.line = line
    self.wiring = wiring
    seams = line.seams
    serverClock = ServerClock(clock: line.seams.clock)
    state = SdkStateStore(files: line.seams.files, log: line.seams.log)
  }

  // MARK: - Start

  /// Loads what is needed and starts nothing that the user would have to see. The
  /// first command of all, so the saved choice counts for every other call.
  ///
  /// - Parameter wrapper: the SDK of another platform that this one works for,
  ///   as it names itself to the server.
  func start(_ config: AdtoConfig, wrapper: String?) {
    self.config = config
    if let wrapper { identity = wrapper }
    seams.log.setDebug(config.debugLogging)
    state.load()
    if state.choice == false { clearWhatANoLeft().map(note(startError:)) }
    serverSettings.load(config)
    sendEventsBeforeAScreen()
  }

  /// A problem of the start that the app should know about.
  func note(startError: String) {
    startErrors.append(startError)
  }

  /// The user sees the app for the first time in this process.
  func screenShown() {
    guard config != nil, !hasShownScreen else { return }
    screenShownAtMs = seams.clock.monoMs()
    // The app can have started in the background before the phone was unlocked.
    readChoiceAgain()
    guard isEnabled else { return slots.links.linksReady() }
    collectWithSettings(.screen) { $0.slots.links.linksReady() }
  }

  /// The app came back to the screen. iOS also says this right after the first
  /// screen, which does no harm.
  func foreground() {
    guard hasShownScreen else { return }
    if isCollecting { slots.install.foreground() }
    if unfinishedOptOut != nil { unfinishedOptOut = turnOff() }
    if let cause = readChoiceAgain(), isEnabled { collectWithSettings(cause) }
    queue.readAgain()
  }

  /// The settings come first, so that what the account chose holds from the
  /// first report on. A no while this waits stops it, and a yes after that no
  /// starts it again by itself. `next` runs in any case.
  ///
  /// Meanwhile `isEnabled` is already true, and links and events already come in.
  /// A slot starts to report at `collectionOn`, not before.
  private func collectWithSettings(_ cause: CollectionCause, then next: @escaping @Sendable (Core) -> Void = { _ in }) {
    let generation = generation
    serverSettings.refresh { core in
      if core.canSend(generation) { core.collectionOn(cause) }
      next(core)
    }
  }

  /// Whether the slots do their work: from `collectionOn` to a no. Later than
  /// `isEnabled`, which is true from the start or the yes on. Outside of it
  /// nothing starts the install part or waits for it.
  private(set) var isCollecting = false

  private func collectionOn(_ cause: CollectionCause) {
    isCollecting = true
    // All in one command: a batch of events looks for a try to register the install
    // only after it, and waits for that try, so that it can carry the install id.
    slots.install.collectionOn(cause)
    queue.start()
    slots.links.collectionOn(cause)
    if cause != .yes { claimLate() }
  }

  /// What an earlier launch could not find out about the install, when this
  /// launch knows whether there is one.
  private func claimLate() {
    let generation = generation
    let install = slots.install.beforeEvents(generation: generation)
    start { line in
      await install()
      await line.run { line in
        let slots = line.core.slots
        // This launch may have registered it after all. Then nothing is left over.
        guard line.core.canSend(generation), !slots.install.registeredThisProcess else { return }
        slots.claims.lateClaimAtStart(generation: generation)
      }
    }
  }

  /// A start in the background sends events only for an install that is already
  /// counted, and only when collection was on before. The first report of a new
  /// one must come from an app that a user opened.
  private func sendEventsBeforeAScreen() {
    guard isEnabled else { return }
    let generation = generation
    let isRegistered = slots.install.registeredBefore()
    start { line in
      guard await isRegistered() else { return }
      await line.run { line in
        // After a screen `collectionOn` does it.
        if line.core.canSend(generation), !line.core.hasShownScreen { line.core.queue.start() }
      }
    }
  }

  // MARK: - Consent

  /// Goes up at every opt-out. Work that started under an older one may not send.
  private(set) var generation = 0
  /// A no that could not be saved, or whose events could not be deleted. A yes
  /// would send them, so it fails until a no has done all of its work. Each return
  /// to the app tries that again.
  private var unfinishedOptOut: AdtoError?

  /// Until the app gives an answer the config decides.
  var isEnabled: Bool {
    guard let config, !state.isUnreadable else { return false }
    return state.choice ?? config.enabled
  }

  /// The user said no, or may have. So nothing is kept for later either.
  var isDenied: Bool { state.isDenied }

  /// Whether a job that started in `generation` may still send.
  func canSend(_ generation: Int) -> Bool {
    isEnabled && generation == self.generation
  }

  /// One command, so no other call can see half of it.
  func setEnabled(_ enabled: Bool) -> Result<Void, AdtoError> {
    if !enabled {
      unfinishedOptOut = turnOff()
      return unfinishedOptOut.map(Result.failure) ?? .success(())
    }
    if let unfinishedOptOut { return .failure(unfinishedOptOut) }
    let wasEnabled = isEnabled
    guard turnOn() else { return .failure(.configuration("Could not clear queued events")) }
    // Before that nothing is sent. The screen starts it.
    if !wasEnabled, hasShownScreen { collectWithSettings(.yes) }
    return .success(())
  }

  /// - Returns: false when events from before are still on the disk. Then the choice
  ///   stays unknown, and the first screen or the next return does this yes again.
  private func turnOn() -> Bool {
    if state.isUnreadable {
      // The choice may have been a no, so nothing from before this yes is sent.
      // Deleted before the yes is saved: a process that ends in between must not
      // send it at the next start.
      state.answerUnreadable()
      guard succeeds(queue.clear) else { return false }
    }
    if isDenied { discardReportsThrough = linkArrivals }
    try? state.save(choice: true)
    return true
  }

  /// The order matters. First nothing more can leave the phone. Then the choice
  /// is saved, before anything is deleted: a process that ends here must find the
  /// no at the next start. No step stops the ones after it.
  private func turnOff() -> AdtoError? {
    discardReportsThrough = linkArrivals
    generation += 1
    for permit in permits.values { permit.revoke() }
    permits = [:]
    isCollecting = false
    queue.stop()
    slots.install.collectionOff()
    for end in waits.values { end() }
    waits = [:]
    let isSaved = succeeds { try state.save(choice: false) }
    slots.claims.collectionOff()
    slots.links.collectionOff()
    slots.telemetry.collectionOff()
    let isCleared = succeeds(queue.clear)
    if !isSaved { return .configuration("Could not save the collection opt-out") }
    return isCleared ? nil : .configuration("Opt-out saved but could not clear queued events")
  }

  /// - Returns: what changed: the choice can be read, also when it is a no, or a yes
  ///   that failed before went through. Nil when nothing did.
  @discardableResult
  private func readChoiceAgain() -> CollectionCause? {
    if state.isUnreadable, state.isAnswered { return turnOn() ? .yes : nil }
    guard state.reload() else { return nil }
    // Links that came while nobody knew are never reported.
    discardReportsThrough = linkArrivals
    if state.choice == false { _ = clearWhatANoLeft() }
    return .reread
  }

  /// Deletes what is there although the app said no: the process ended in the
  /// middle of an opt-out, or an older SDK left it.
  ///
  /// - Returns: what went wrong.
  private func clearWhatANoLeft() -> String? {
    let isCleared = succeeds(queue.clear)
    let isForgotten = succeeds(state.clearOldContext)
    if isCleared, isForgotten { return nil }
    let problem = "Could not clear activity saved before the opt-out"
    unfinishedOptOut = .configuration(problem)
    return problem
  }

  private func succeeds(_ step: () throws -> Void) -> Bool {
    do { try step() } catch { return false }
    return true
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

  /// How to end the sleeps and reads that jobs wait for. See `AdtoLine.sleep`.
  private var waits: [Int: () -> Void] = [:]
  private var lastWait = 0

  /// - Returns: nil when work of this generation may no longer send. Then there is
  ///   nothing to wait for.
  func addWait(_ generation: Int, _ end: @escaping () -> Void) -> Int? {
    guard canSend(generation) else { return nil }
    lastWait += 1
    waits[lastWait] = end
    return lastWait
  }

  func removeWait(_ id: Int) {
    waits[id] = nil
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

  /// Forgets the customer at once. An event that is queued already keeps its own.
  func logout(_ done: Answer<Void>) {
    if state.isUnreadable { state.recordLogout() }
    guard !isDenied else {
      done.give(())
      return
    }
    state.setCustomer(nil)
    slots.telemetry.logout(done)
  }

  /// Answers when what is queued was sent.
  func flush(_ done: Answer<Void>) {
    queue.flush(done)
  }

  /// Queues an event, with what belongs to every event: the customer, the time,
  /// the last link and this process.
  ///
  /// - Parameter unlessRepeated: see `EventQueue.add`.
  func record(_ event: JsonObject, unlessRepeated: Bool = false) {
    guard config != nil, !isDenied else { return }
    var event = event
    if event["customer_id"]?.string == nil { event["customer_id"] = Json(state.customerID) }
    event["client_timestamp"] = .string(IsoTime.text(ms: seams.clock.wallMs()))
    event[ServerClock.eventGapKey] = Json(serverClock.gapToRecordMs)
    if let open = state.lastOpen {
      event["open_slug"] = .string(open.slug)
      event["open_click_id"] = Json(open.clickID)
      event["open_at"] = .string(IsoTime.text(ms: open.openedAtMs))
      event[ServerClock.openGapKey] = Json(open.clockGapMs)
    }
    event["session_id"] = .string(sessionID)
    queue.add(event, unlessRepeated: unlessRepeated)
  }

  // MARK: - The install

  /// The server's id of this install, for the reports that name it.
  var installID: String? { state.installID ?? slots.install.installID }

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
      // A start that was refused has said why.
      let notStarted = ["Adto is not initialized. Call initialize() first."]
      answer.give(AdtoDiagnostics(startErrors: startErrors.isEmpty ? notStarted : startErrors, warnings: []))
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
