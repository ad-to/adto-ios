/// Why work starts.
enum CollectionCause: Sendable {
  /// The first screen of this process, with collection on.
  case screen
  /// The app turned collection on.
  case yes
  /// The saved choice could not be read at the start, and now it can.
  case reread
}

// The parts of the SDK behind `Core`, one protocol for each. `Core` calls them
// on the line, so none of these methods may block. Work that waits is returned
// as a `Job`, which the caller runs beside the line, or started with
// `Core.start`. An object behind a protocol lives as long as its `Core` and can
// hold it `unowned`.

/// Registers the install.
protocol InstallSlot: AnyObject {
  /// Collection is on and a screen was shown: register the install if that is
  /// still open, and count the day.
  func collectionOn(_ cause: CollectionCause)
  /// Part of the opt-out command, which runs again at each return to the app while
  /// a no could not be saved: so this can come more than once. Ends timers and
  /// waits, not the job that has to write down how its try ended.
  func collectionOff()
  /// The app came back to the screen, while collection is on.
  func foreground()

  /// What this part knows of the server's id, for when `SdkStateStore.installID`
  /// has none. Nil until the server has answered, now or in an earlier launch.
  var installID: String? { get }
  /// This process registered the install, so late answers are on their way here.
  var registeredThisProcess: Bool { get }
  /// Whether an earlier launch settled the install and that is true for this
  /// phone, not for the one a backup came from.
  func registeredBefore() -> Job<Bool>

  /// Tries again now if a try is due. With `force` (a connection just worked or may
  /// work again) also before its time, but only when the last try failed for the
  /// connection and ended at least 30 s ago. Does nothing while a try runs, when the
  /// install is registered, or when it was given up.
  func retry(force: Bool)
  /// The server no longer knows the install with this id, which a batch of events
  /// named. The answer can come late: do nothing when the install no longer has it.
  func recover(_ refusedID: String)
  /// Ends when events can carry the install id, or when it took too long.
  func beforeEvents(generation: Int) -> Job<Void>
}

/// What the phone knows about the tap that led to the install.
struct InstallSignals: Sendable, Equatable {
  /// The AdTo link on the pasteboard.
  var pasteboardLink: String?
  var appleAdsToken: String?
}

/// Reads those signals, also when they come late.
protocol ClaimsSlot: AnyObject {
  /// Within the time an install may wait.
  ///
  /// - Parameter isRecovery: the install was registered before, so the
  ///   pasteboard is left alone.
  func signals(isRecovery: Bool, generation: Int) -> Job<InstallSignals>
  /// The server answered the install.
  func afterRegistered(_ install: AdtoInstall, generation: Int)
  /// A later launch, after its first screen. Not called when this one registered the
  /// install.
  func lateClaimAtStart(generation: Int)
  /// Part of the opt-out command.
  func collectionOff()
}

enum LinkSource: Sendable {
  /// iOS handed it to the app.
  case system
  /// The user tapped it inside the app, and the app called `handleUrl`.
  case inApp
}

/// One link on its way through the SDK.
struct LinkArrival: Sendable, Equatable {
  /// As it came, never changed.
  var url: String
  var source: LinkSource
  /// Counts every link in the order in which they entered. The first is 1.
  var number: Int
  var receivedAtMs: Int64
  /// The consent generation in which it entered.
  var generation: Int
}

/// Links that open the app.
protocol LinkSlot: AnyObject {
  func arrive(_ link: LinkArrival)
  /// The same for a link from inside the app. The answer is nil when it is not
  /// an AdTo link.
  func handleUrl(_ link: LinkArrival, _ answer: Answer<AdtoLinkClick>)
  /// The app passed on what its first scene was opened with, a link or none:
  /// no other link can be the launch link now.
  func sceneConnected()
  /// Links can be worked on. Once per process, also with collection off.
  func linksReady()
  /// Reports links that waited for a yes.
  func collectionOn(_ cause: CollectionCause)
  /// Part of the opt-out command.
  func collectionOff()
  /// Can come before anything else: an app can listen before it starts the SDK.
  func listenerAdded(_ id: Listeners<AdtoLinkClick>.ID)
  /// Answers when the launch link is known.
  func initialLink(_ answer: Answer<AdtoLinkClick>)
}

/// Links the app makes or reads. They need no consent and no screen.
protocol LinkApiSlot: AnyObject {
  func createLink(_ request: AdtoLinkRequest, _ reply: Reply<AdtoLink>)
  func createReferralLink(customerID: String, campaign: String?, _ reply: Reply<AdtoLink>)
  func resolveLink(username: String, slug: String, _ reply: Reply<AdtoLinkResolution>)
}

/// What became of a batch of events.
enum BatchOutcome: Sendable {
  /// The server has them.
  case accepted
  /// The server will never take them, so sending them again is no use.
  case refused
  /// Keep them for the next time.
  case keep
}

/// The customer and what they do in the app.
protocol TelemetrySlot: AnyObject {
  func identify(_ user: AdtoUser)
  /// The state has forgotten the customer already. Answers when what is queued was
  /// sent. Not called under a no.
  func logout(_ done: Answer<Void>)
  func trackEvent(_ name: String, data: [String: AdtoValue])
  func trackConversion(_ conversion: AdtoConversion)
  func trackScreenView(_ name: String, params: [String: AdtoValue])
  /// Sends one batch of the queue. The events are as they were queued. See
  /// `Core.sendEvents`.
  func sendBatch(_ events: [JsonObject], generation: Int) -> Job<BatchOutcome>
  /// Part of the opt-out command.
  func collectionOff()
}

/// What the app can ask the SDK about.
protocol InsightSlot: AnyObject {
  /// `Core` fills in the start errors.
  func diagnostics(_ answer: Answer<AdtoDiagnostics>)
  func attribution(_ reply: Reply<AdtoInstall?>)
}

struct Slots {
  var install: any InstallSlot = NoInstall()
  var claims: any ClaimsSlot = NoClaims()
  var links: any LinkSlot = NoLinks()
  var linkApi: any LinkApiSlot = NoLinkApi()
  var telemetry: any TelemetrySlot
  var insight: any InsightSlot = NoInsight()
}

// MARK: - Until a part is built

// These do nothing. They still answer whoever waits for an answer.

final class NoInstall: InstallSlot {
  func collectionOn(_ cause: CollectionCause) {}
  func collectionOff() {}
  func foreground() {}
  var installID: String? { nil }
  var registeredThisProcess: Bool { false }
  func registeredBefore() -> Job<Bool> { { false } }
  func retry(force: Bool) {}
  func recover(_ refusedID: String) {}
  func beforeEvents(generation: Int) -> Job<Void> { {} }
}

final class NoClaims: ClaimsSlot {
  func signals(isRecovery: Bool, generation: Int) -> Job<InstallSignals> { { InstallSignals() } }
  func afterRegistered(_ install: AdtoInstall, generation: Int) {}
  func lateClaimAtStart(generation: Int) {}
  func collectionOff() {}
}

final class NoLinks: LinkSlot {
  func arrive(_ link: LinkArrival) {}
  func handleUrl(_ link: LinkArrival, _ answer: Answer<AdtoLinkClick>) { answer.give(nil) }
  func sceneConnected() {}
  func linksReady() {}
  func collectionOn(_ cause: CollectionCause) {}
  func collectionOff() {}
  func listenerAdded(_ id: Listeners<AdtoLinkClick>.ID) {}
  func initialLink(_ answer: Answer<AdtoLinkClick>) { answer.give(nil) }
}

final class NoLinkApi: LinkApiSlot {
  private var notYet: AdtoError { .configuration("This version of the AdTo SDK cannot do this yet") }
  func createLink(_ request: AdtoLinkRequest, _ reply: Reply<AdtoLink>) { reply.give(.failure(notYet)) }
  func createReferralLink(customerID: String, campaign: String?, _ reply: Reply<AdtoLink>) {
    reply.give(.failure(notYet))
  }
  func resolveLink(username: String, slug: String, _ reply: Reply<AdtoLinkResolution>) {
    reply.give(.failure(notYet))
  }
}

/// Queues nothing. Another AdTo SDK that the app used before can have left events
/// on the phone, and those are sent.
final class NoTelemetry: TelemetrySlot {
  private unowned let core: Core
  init(_ core: Core) { self.core = core }

  func identify(_ user: AdtoUser) {}
  func logout(_ done: Answer<Void>) { core.flush(done) }
  func trackEvent(_ name: String, data: [String: AdtoValue]) {}
  func trackConversion(_ conversion: AdtoConversion) {}
  func trackScreenView(_ name: String, params: [String: AdtoValue]) {}
  func sendBatch(_ events: [JsonObject], generation: Int) -> Job<BatchOutcome> {
    core.sendEvents(events, generation: generation)
  }
  func collectionOff() {}
}

final class NoInsight: InsightSlot {
  func diagnostics(_ answer: Answer<AdtoDiagnostics>) { answer.give(AdtoDiagnostics(startErrors: [], warnings: [])) }
  func attribution(_ reply: Reply<AdtoInstall?>) { reply.give(.success(nil)) }
}
