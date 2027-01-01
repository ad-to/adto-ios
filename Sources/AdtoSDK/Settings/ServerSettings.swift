/// When the settings are fetched, and who waits for them. Part of `Core`, so
/// only the line touches it.
final class ServerSettings {
  /// How long the first launch waits for them. A first request on a slow
  /// connection takes about two seconds.
  static let firstWaitMs: Int64 = 2_500
  /// How long a link of the account's own domain waits for the account's name.
  static let accountWaitMs: Int64 = 1_500
  /// How long the request waits for the app's bundle id, and then goes without.
  static let appInfoWaitMs: Int64 = 3_000

  private unowned let core: Core
  private var store: SdkSettingsStore
  /// Who waits for the running request, by the consent generation it belongs to.
  /// There is at most one request in each.
  private var waiting: [Int: [Answer<SdkSettings>]] = [:]
  private var hasHintedAdReports = false

  init(core: Core) {
    self.core = core
    store = SdkSettingsStore(files: core.seams.files)
  }

  /// Nil until the server has answered, in this launch or an earlier one.
  var current: SdkSettings? { store.settings }

  /// Whether `current` is new enough that no request is needed.
  var isFresh: Bool { store.isFresh(nowMs: core.seams.clock.wallMs()) }

  /// Reads the file. Sends nothing.
  func load(_ config: AdtoConfig) {
    store.load(owner: SdkSettingsStore.owner(of: config))
    // Old ones may no longer be true. A request follows then.
    if isFresh { hintAdReports() }
  }

  /// Once in a launch, and only with debug logging.
  private func hintAdReports() {
    guard !hasHintedAdReports, let hint = core.adReportsHint else { return }
    hasHintedAdReports = true
    core.seams.log.debug(hint)
  }

  /// Fetches them if they are old and collection is on. Nobody waits.
  func refresh() {
    guard core.isEnabled, !isFresh else { return }
    _ = fetch()
  }

  /// The same, then runs `next` on the line. At once, except when there are no
  /// settings at all: then after the answer, or when the wait is over. The
  /// request goes on after that, so its answer is there for the next launch.
  /// Consent can have changed when `next` runs.
  func refresh(then next: @escaping @Sendable (Core) -> Void) {
    refresh()
    guard current == nil, core.isEnabled else { return next(core) }
    let settings = wait(ms: Self.firstWaitMs)
    core.start { line in
      _ = await settings()
      await line.run { next($0.core) }
    }
  }

  /// The account of the key, for a link that does not name it. Nil when the SDK
  /// does not know it and the server does not say it in time.
  func accountUsername() -> Job<String?> {
    if let username = current?.username, !username.isEmpty { return { username } }
    let settings = wait(ms: Self.accountWaitMs)
    return { await settings()?.username }
  }

  /// Ends when the request that is on its way has ended, or after `firstWaitMs`. Then
  /// `current` is as new as it gets. At once when there is none: this starts no request.
  func runningRequest() -> Job<Void> {
    guard waiting[core.generation] != nil else { return {} }
    let settings = Answer<SdkSettings>()
    waiting[core.generation]?.append(settings)
    let end = limited(settings, ms: Self.firstWaitMs)
    return { _ = await end() }
  }

  // MARK: - The request

  private func wait(ms: Int64) -> Job<SdkSettings?> {
    limited(fetch(), ms: ms)
  }

  private func limited(_ settings: Answer<SdkSettings>, ms: Int64) -> Job<SdkSettings?> {
    let limit = core.seams.scheduler.after(ms) { settings.give(nil) }
    return {
      let settings = await settings.value()
      limit.cancel()
      return settings
    }
  }

  /// Joins the running request. The answer is nil when there is none, and when
  /// collection is off.
  private func fetch() -> Answer<SdkSettings> {
    let answer = Answer<SdkSettings>()
    guard core.isEnabled else {
      answer.give(nil)
      return answer
    }
    let generation = core.generation
    let isRunning = waiting[generation] != nil
    waiting[generation, default: []].append(answer)
    if isRunning { return answer }
    core.start { line in
      let settings = await Self.request(line, generation: generation)
      await line.run { $0.core.serverSettings.ended(settings, generation: generation) }
    }
    return answer
  }

  private func ended(_ settings: SdkSettings?, generation: Int) {
    // An answer that came after a no is for nobody.
    let settings = core.canSend(generation) ? settings : nil
    if let settings {
      store.save(settings, nowMs: core.seams.clock.wallMs())
      hintAdReports()
    }
    for answer in waiting.removeValue(forKey: generation) ?? [] { answer.give(settings) }
    if let settings { core.registrar?.appleAdReports.decide(settings) }
  }

  private static func request(_ line: AdtoLine, generation: Int) async -> SdkSettings? {
    let appInfo = await line.run { $0.core.device.appInfo(generation: generation) }
    let bundleID = await line.seams.within(appInfoWaitMs, appInfo)?.bundleID
    let query = bundleID.map { "?package=\(UrlText.queryComponent($0))" } ?? ""
    let call = ApiCall(method: .get, path: "/api/v1/sdk-config\(query)", origin: .sdk(generation: generation))
    do throws(AdtoError) {
      return try await ApiClient(line).model(call, failure: "Failed to read the app settings") { json in
        // An answer about something else would be kept as settings with all the
        // defaults.
        let settings = SdkSettings(json)
        return settings.appID.isEmpty ? nil : settings
      }
    } catch {
      // Not the message, which can be the server's own text.
      let end = error.statusCode.map { "HTTP \($0)" } ?? "no answer"
      line.seams.log.debug("The app settings were not refreshed (\(end))")
      return nil
    }
  }
}
