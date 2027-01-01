/// Registers the install, once for each install however often the app is opened and
/// however many tries it takes.
final class InstallRegistrar: InstallSlot {
  /// The wait after the first failed try, the second, and so on. The last one is
  /// for all that follow.
  static let retryWaitsMs: [Int64] = [30_000, 120_000, 300_000, 600_000]
  /// The least time after a failed try before the return to the app, or a request
  /// that went through, starts another one.
  static let retrySpacingMs: Int64 = 30_000

  private unowned let core: Core
  /// The saved state of the install, also for the late signals.
  let store: InstallStateStore
  private(set) lazy var appleAdReports = AppleAdReports(core, store)

  /// There is never more than one at a time: two could register the install twice.
  private var isTrying = false
  /// No try will follow in this process, whatever happens. Only `recover` starts
  /// again. Not before `isChecked`: then a yes after a no asks the phone again.
  private(set) var isSettled = false
  /// The last try had no connection, so one that works again can start the next.
  private var hadNoConnection = false
  private var endedAtMs: Int64 = 0
  private var failures = 0
  /// When the next try is due. Nil: only a new start or a yes brings one.
  private var retryAtMs: Int64?
  private var timer: (any Cancellable)?
  /// Who waits for the running try.
  private var waiting: [Answer<Void>] = []
  /// Who only waits until the running try has compared the file with this phone.
  private var looking: [Answer<Void>] = []

  /// What the last request took with it: the one that the server answers.
  private var sent = InstallSignals()

  private(set) var registeredThisProcess = false
  /// Whether `store.current` is surely of this phone: a try could compare the two, or
  /// this process registered it. When the phone does not tell its date in time, only
  /// events name the id in the file.
  private(set) var isChecked = false

  init(_ core: Core) {
    self.core = core
    store = InstallStateStore(files: core.seams.files)
  }

  // MARK: - The slot

  func collectionOn(_ cause: CollectionCause) {
    core.pingOncePerDay()
    // For an install that is settled. A try does it for the others.
    appleAdReports.decide()
    if !isSettled { start() }
  }

  /// The try that runs goes on without its waits, to save how it ended. An answer
  /// on its way is still kept.
  func collectionOff() {
    stopTimer()
    letGo()
  }

  func foreground() {
    retry(force: true)
  }

  var installID: String? { store.current?.installID }

  func registeredBefore() -> Job<Bool> {
    // The phone is only asked when there is something to compare.
    guard let saved = store.saved(), saved.isSettled(nowMs: core.seams.clock.wallMs()) else { return { false } }
    if store.current != nil, !isChecked, core.isCollecting {
      // The phone did not tell its date to the try before. Another one asks again, and
      // registers the install when the file came with a backup. Nobody waits for that.
      start()
      let answer = Answer<Void>()
      looking.append(answer)
      return {
        await answer.value()
        return false
      }
    }
    let line = core.line
    let generation = core.generation
    return {
      let dates = await InstallReads.installDates(line, generation: generation)
      return await line.run { line in
        // Once a try has begun it knows better, and there can be a new id.
        guard line.core.canSend(generation), line.core.registrar?.store.current == nil else { return false }
        guard saved.isOfThisPhone(dates) else {
          // The id came with the same backup, and no report may name it.
          line.core.state.setInstallID(nil)
          return false
        }
        // Events go out on this answer, so a date that this phone did not tell is not
        // enough: the file can have come with a backup.
        guard saved.documentsCreatedMs == nil || dates?.documentsCreatedMs != nil else { return false }
        line.core.adopt(saved.installID)
        return true
      }
    }
  }

  /// - Parameter force: a connection just worked, or may work again. So a try that
  ///   had none starts before its time, but not one that the server refused.
  func retry(force: Bool) {
    guard core.isCollecting else { return }
    let isEarly = force && hadNoConnection && nowMs - endedAtMs >= Self.retrySpacingMs
    if isDue || isEarly { start() }
  }

  func recover(_ refusedID: String) {
    // While a try runs its answer decides, and a later batch asks again.
    guard !isTrying, core.isCollecting, refusedID == core.installID, store.current?.recoveredFrom != refusedID
    else { return }
    core.seams.log.debug("The server no longer has this install. It is registered again")
    store.startAgain(insteadOf: refusedID, nowMs: core.seams.clock.wallMs())
    core.state.setInstallID(nil)
    isSettled = false
    failures = 0
    start()
  }

  func beforeEvents(generation: Int) -> Job<Void> {
    guard core.canSend(generation) else { return {} }
    if core.installID == nil, isDue { start() }
    guard isTrying else { return {} }
    let answer = Answer<Void>()
    waiting.append(answer)
    return { await answer.value() }
  }

  // MARK: - When

  /// Runs on while the phone sleeps, which a timer may not do.
  private var nowMs: Int64 { core.seams.clock.monoMs() }

  private var isDue: Bool { retryAtMs.map { $0 <= nowMs } ?? false }

  private func stopTimer() {
    timer?.cancel()
    timer = nil
    retryAtMs = nil
  }

  private func retry(afterMs ms: Int64) {
    retryAtMs = nowMs + ms
    timer = core.after(ms) { $0.core.registrar?.retry(force: false) }
  }

  private func letGo() {
    for answer in waiting { answer.give(()) }
    waiting = []
    looked()
  }

  private func looked() {
    for answer in looking { answer.give(()) }
    looking = []
  }

  // MARK: - One try

  /// How a try ended.
  fileprivate enum End: Sendable {
    case settled
    case inFlight(leftMs: Int64)
    /// - Parameter isFromElsewhere: something in between answered, not the server. That
    ///   connection works, so only the timer brings the next try: when a server is
    ///   down, not every phone may ask again at once.
    case failed(InstallFailure, retryAfterMs: Int64? = nil, isFromElsewhere: Bool = false)
  }

  /// Does nothing while a try runs.
  private func start() {
    guard !isTrying else { return }
    isTrying = true
    stopTimer()
    let generation = core.generation
    core.start { line in
      let end = await InstallTry(line: line, generation: generation).run()
      await line.run { $0.core.registrar?.ended(end, generation: generation) }
    }
  }

  private func ended(_ end: End, generation: Int) {
    isTrying = false
    endedAtMs = nowMs
    hadNoConnection = false
    if case .settled = end {
      isSettled = isChecked
    } else if !core.canSend(generation) {
      // It ended because of a no. When a yes followed, that yes is still waiting.
      if core.isCollecting { return start() }
    } else if case .inFlight(let leftMs) = end {
      retry(afterMs: leftMs + 1_000)
    } else if case .failed(let failure, let retryAfterMs, let isFromElsewhere) = end {
      hadNoConnection = failure.isFixedByAConnection && !isFromElsewhere
      if failure.isTransient {
        let waitMs = Self.retryWaitsMs[min(failures, Self.retryWaitsMs.count - 1)]
        failures += 1
        retry(afterMs: max(waitMs, retryAfterMs ?? 0))
      }
    }
    letGo()
  }

  fileprivate enum Beginning: Sendable {
    case register(InstallState)
    case over(End)
  }

  /// The first step of a try: whether there is something to register.
  fileprivate func begin(_ dates: InstallDates?, generation: Int) -> Beginning {
    defer { looked() }
    // A no may have ended the read of the dates. A file without them could not be
    // told from that of another install, so none is written.
    guard core.canSend(generation) else { return .over(.failed(.interrupted)) }
    let saved = store.saved()
    if saved?.isOfThisPhone(dates) == false {
      // The id came with the same backup.
      core.state.setInstallID(nil)
    }
    if saved?.documentsCreatedMs == nil || dates?.documentsCreatedMs != nil { isChecked = true }
    let decision = store.begin(dates, nowMs: core.seams.clock.wallMs())
    // Before the reads, so that the request can say how it went.
    appleAdReports.decide()
    switch decision {
    case .start(let state): return .register(state)
    case .inFlight(let leftMs): return .over(.inFlight(leftMs: leftMs))
    case .tracked:
      core.adopt(store.current?.installID)
      return .over(.settled)
    case .abandoned:
      core.seams.log.debug("The install is not registered: it was tried for 14 days")
      return .over(.settled)
    }
  }

  /// In the step that signs a request: what may go with it now. The switch for the Apple
  /// Ads token can have gone off since the read.
  fileprivate func take(_ signals: InstallSignals) -> InstallSignals {
    sent = signals
    if !core.wantsAppleAdsToken {
      sent.appleAdsToken = nil
      sent.isAppleAdsWanted = false
    }
    return sent
  }

  /// The server has the install. This counts after a no too, or the next yes would
  /// register it again.
  fileprivate func registered(_ install: AdtoInstall, id: String, generation: Int) {
    // The file with the state of the install first: it alone is enough for the next
    // launch. A repeated answer is about an earlier request, which may have had no token.
    let hasToken = sent.appleAdsToken != nil && !install.replayed
    store.registered(
      id, hasToken: hasToken, isTokenOpen: sent.isAppleAdsWanted && !hasToken, nowMs: core.seams.clock.wallMs())
    core.state.setInstallID(id)
    registeredThisProcess = true
    isChecked = true
    core.seams.log.debug("The install is registered")
    appleAdReports.installRegistered()
    core.publish(install)
    if core.canSend(generation) { core.slots.claims.afterRegistered(install, generation: generation) }
  }

  /// - Returns: the failure as it is saved.
  fileprivate func failed(_ failure: InstallFailure, generation: Int) -> InstallFailure {
    let failure = core.canSend(generation) ? failure : .interrupted
    store.failed(failure, nowMs: core.seams.clock.wallMs())
    core.seams.log.debug("The install was not registered (\(failure.text))")
    return failure
  }
}

/// One try, beside the line: reads the phone and sends the request, a second time
/// when that can help.
private struct InstallTry: Sendable {
  static let timeoutMs: Int64 = 15_000
  /// A server that asks for a longer wait ends the try. The next one follows then.
  static let maxRetryAfterMs: Int64 = 10_000

  let line: AdtoLine
  let generation: Int

  private enum Answer: Sendable {
    case registered(AdtoInstall, id: String)
    case failed(InstallFailure, retryAfterMs: Int64?, isFromElsewhere: Bool = false)
  }

  func run() async -> InstallRegistrar.End {
    let dates = await InstallReads.installDates(line, generation: generation)
    let state: InstallState
    switch await line.run({ $0.core.registrar?.begin(dates, generation: generation) }) {
    case .register(let begun): state = begun
    case .over(let end): return end
    case nil: return .settled
    }
    let reads = await InstallReads.all(line, dates: dates, state: state, generation: generation)
    var answer = await post(state, reads)
    if case .failed(let failure, let retryAfterMs, isFromElsewhere: false) = answer, failure.isWorthASecondRequest,
      retryAfterMs ?? 0 <= Self.maxRetryAfterMs,
      await line.sleep(retryAfterMs ?? RetryPolicy.backoffMs(attempt: 1), generation: generation)
    {
      answer = await post(state, reads)
    }
    return await line.run { [answer] line in
      switch answer {
      case .registered(let install, let id):
        line.core.registrar?.registered(install, id: id, generation: generation)
        return .settled
      case .failed(let failure, let retryAfterMs, let isFromElsewhere):
        let failure = line.core.registrar?.failed(failure, generation: generation) ?? failure
        return .failed(failure, retryAfterMs: retryAfterMs, isFromElsewhere: isFromElsewhere)
      }
    }
  }

  private func post(_ state: InstallState, _ reads: InstallReads) async -> Answer {
    let call = ApiCall(
      method: .post, path: "/api/v1/app-installs",
      body: { core in
        var reads = reads
        if let registrar = core.registrar { reads.signals = registrar.take(reads.signals) }
        return InstallBody.json(state, reads, core)
      },
      origin: .sdk(generation: generation), timeoutMs: Self.timeoutMs)
    let response: HttpResponse?
    do throws(TransportException) {
      response = try await ApiClient(line).send(call)
    } catch {
      return .failed(.transport(error.kind), retryAfterMs: nil)
    }
    guard let response else { return .failed(.interrupted, retryAfterMs: nil) }
    let json = Json(response.body)?.object
    // The server puts its id on every answer and never redirects this request. Other
    // answers are from something in between, such as a gateway whose server is down.
    let isFromServer = response.headers["x-request-id"] != nil && !(300..<400).contains(response.status)
    guard (200..<300).contains(response.status) else {
      let nowMs = await line.run { $0.core.serverClock.nowMs }
      return .failed(
        isFromServer
          ? .http(response.status, serverCode: json?["error"]?.object?["code"]?.string) : .transport(.connection),
        retryAfterMs: RetryPolicy.retryAfterMs(response.headers["retry-after"], nowMs: nowMs),
        isFromElsewhere: !isFromServer)
    }
    guard isFromServer else { return .failed(.transport(.connection), retryAfterMs: nil, isFromElsewhere: true) }
    guard let json, let id = json["install_id"]?.string, !id.isEmpty else { return .failed(.other, retryAfterMs: nil) }
    return .registered(AdtoInstall(json), id: id)
  }
}

extension Core {
  /// The install part itself, for its own jobs and for the late signals.
  var registrar: InstallRegistrar? { slots.install as? InstallRegistrar }

  /// Takes over the id from the file of a registered install. Another AdTo SDK can
  /// have left it only there, and when the two differ the app was closed before the
  /// newer one was in the state too.
  fileprivate func adopt(_ installID: String?) {
    if let installID { state.setInstallID(installID) }
  }
}
