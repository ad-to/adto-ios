import Foundation

#if canImport(UIKit)
import UIKit
#endif

/// AdTo: deep links and install attribution.
///
/// Use `Adto.shared`. Every method can be called from any thread, and calls
/// take effect in the order in which they were made.
@available(iOSApplicationExtension, unavailable)
public final class Adto: Sendable {
  private struct State {
    var isStarted = false
    var hasWarned = false
    /// The app called `initialize`, and the SDK did not start.
    var wasRefused = false
  }

  private let line: AdtoLine
  private let starts: (any AppStarts)?
  private let state = Locked(State())

  /// - Parameter starts: nil when nothing tells the SDK that a screen was shown.
  init(line: AdtoLine, starts: (any AppStarts)? = nil) {
    self.line = line
    self.starts = starts
  }

  // MARK: - Start

  /// Starts the SDK. Call once in `application(_:didFinishLaunchingWithOptions:)`
  /// or in the `init()` of your SwiftUI `App`. Returns at once and never throws;
  /// problems show in `diagnostics()`.
  public func initialize(_ config: AdtoConfig) {
    initialize(config, wrapper: nil)
  }

  /// - Parameter wrapper: how an SDK that is built on this one names itself to the
  ///   server, such as "flutter_adto/2.0.0".
  func initialize(_ config: AdtoConfig, wrapper: String?) {
    var config = config
    // A key that was read from a file can end with a new line. The server signs
    // with the key alone.
    config.apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    let problem: String? = state.withLock { [config] state in
      if state.isStarted { return "AdTo is already initialized. The second call to initialize was ignored." }
      if config.apiKey.isEmpty {
        return "AdTo was not initialized: the API key is empty."
      }
      if config.isUnprotected {
        return "AdTo was not initialized: baseUrl must begin with https://, except for a server on your own computer."
      }
      // Last, because only an SDK that starts may leave its mark.
      let identity = wrapper ?? SDKVersion.identity
      let first = line.seams.mark.leave(identity)
      if first != identity {
        return "AdTo was not initialized: another AdTo SDK (\(first)) has already started in this app. Keep only one."
      }
      state.isStarted = true
      // Inside the lock: no other call may get into the queue before this one.
      line.post { $0.core.start(config, wrapper: wrapper) }
      return nil
    }
    guard let problem else {
      // After the start is in the queue: a screen before it would be for nobody.
      starts?.observe(line)
      return
    }
    state.withLock { $0.wasRefused = true }
    line.seams.log.warn(problem)
    line.post { $0.core.note(startError: problem) }
  }

  private static let notStarted = AdtoError.configuration("Adto is not initialized")

  private var isStarted: Bool { state.withLock { $0.isStarted } }

  private func requireStart() throws {
    if !isStarted { throw Self.notStarted }
  }

  /// For calls that return nothing: before the start they are dropped, with one
  /// warning for all of them.
  private func post(_ command: @escaping AdtoLine.Command) {
    let warning: String? = state.withLock { state in
      guard !state.isStarted, !state.hasWarned else { return nil }
      state.hasWarned = true
      return state.wasRefused
        ? "AdTo did not start, so its calls do nothing. startErrors in diagnostics() says why."
        : "Call Adto.shared.initialize first. Until then the other calls do nothing."
    }
    if let warning { line.seams.log.warn(warning) }
    if isStarted { line.post(command) }
  }

  // MARK: - Consent

  /// Turns collection on or off and saves the choice. Throws `AdtoError` if an
  /// opt-out could not be saved or finished, or if a yes could not delete the
  /// events from before it. While the app keeps running, the SDK tries that again
  /// when the user comes back to it.
  ///
  /// A yes also fails while an earlier opt-out is not finished. Then only the
  /// opt-out is tried again: call `setEnabled(true)` again later.
  ///
  /// The choice also counts when the caller's task is cancelled, and this never
  /// throws `CancellationError`.
  public func setEnabled(_ enabled: Bool) async throws {
    try requireStart()
    try await result(on: line) { $0.core.setEnabled(enabled) }.get()
  }

  /// Whether collection is on now.
  public func isEnabled() async -> Bool {
    await result(on: line) { $0.core.isEnabled }
  }

  // MARK: - Customer and events

  /// Names the signed-in customer. A repeat with the same values sends nothing. Only
  /// the first one after `setEnabled(true)` turned collection on is sent once more: the
  /// one from before can be too old by then, or an opt-out deleted it.
  public func identify(
    customerId: String, name: String? = nil, email: String? = nil, phone: String? = nil,
    gender: AdtoGender? = nil, signInMethod: AdtoSignInMethod? = nil
  ) {
    let user = AdtoUser(
      customerId: customerId, name: name, email: email, phone: phone, gender: gender, signInMethod: signInMethod)
    post { $0.core.identify(user) }
  }

  /// Forgets the customer, then sends what is queued. Returns when that send
  /// has ended.
  public func logout() async {
    guard isStarted else { return }
    _ = await answer(from: line) { $0.core.logout($1) }
  }

  /// Records a custom event.
  public func trackEvent(_ name: String, data: [String: AdtoValue] = [:]) {
    post { $0.core.trackEvent(name, data: data) }
  }

  /// Records a purchase, renewal or refund.
  public func trackConversion(
    revenue: Double, currency: String? = nil, eventName: String? = nil, productId: String? = nil,
    transactionId: String? = nil, originalTransactionId: String? = nil, store: AdtoStore? = nil,
    purchaseType: AdtoPurchaseType? = nil, quantity: Int? = nil, appStoreJWS: String? = nil,
    transactionType: AdtoTransactionType = .purchase, metadata: [String: AdtoValue] = [:]
  ) {
    let conversion = AdtoConversion(
      revenue: revenue, currency: currency, eventName: eventName, productId: productId, transactionId: transactionId,
      originalTransactionId: originalTransactionId, store: store, purchaseType: purchaseType, quantity: quantity,
      appStoreJWS: appStoreJWS, transactionType: transactionType, metadata: metadata)
    post { $0.core.trackConversion(conversion) }
  }

  /// Records that a screen was shown.
  public func trackScreenView(_ name: String, params: [String: AdtoValue] = [:]) {
    post { $0.core.trackScreenView(name, params: params) }
  }

  /// Sends queued events now.
  public func flush() async {
    guard isStarted else { return }
    _ = await answer(from: line) { $0.core.flush($1) }
  }

  // MARK: - Links

  /// Links that open the app. Each read gives a new stream. A link that arrived
  /// up to 60 seconds before the first stream goes to that stream only.
  ///
  /// Read each stream in one loop until its task is cancelled. A stream that you
  /// keep but no longer read is still a listener: it can take the link that
  /// waited, and collects all later ones.
  public var linkClicks: AsyncStream<AdtoLinkClick> {
    let (id, stream) = line.linkListeners.add()
    line.post { $0.core.slots.links.listenerAdded(id) }
    return stream
  }

  /// Call from SwiftUI's `onOpenURL`.
  public func receive(_ url: URL) {
    let url = url.absoluteString
    post { $0.core.receive(url) }
  }

  #if canImport(UIKit)
  /// Call from `scene(_:willConnectTo:options:)`.
  @MainActor
  public func receive(_ connectionOptions: UIScene.ConnectionOptions) {
    // Only the text leaves the main thread: UIKit's objects can't.
    let url =
      connectionOptions.userActivities.lazy.compactMap(Self.link).first
      ?? connectionOptions.urlContexts.first?.url.absoluteString
    post { $0.core.sceneConnected(url) }
  }

  /// Call from `scene(_:continue:)`.
  @MainActor
  public func receive(_ userActivity: NSUserActivity) {
    guard let url = Self.link(userActivity) else { return }
    post { $0.core.receive(url) }
  }

  /// Call from `scene(_:openURLContexts:)`.
  @MainActor
  public func receive(_ urlContexts: Set<UIOpenURLContext>) {
    for url in urlContexts.map(\.url.absoluteString) {
      post { $0.core.receive(url) }
    }
  }

  @MainActor
  private static func link(_ userActivity: NSUserActivity) -> String? {
    guard userActivity.activityType == NSUserActivityTypeBrowsingWeb else { return nil }
    return userActivity.webpageURL?.absoluteString
  }
  #endif

  /// The link that started the app, or nil.
  ///
  /// An app that calls `receive(connectionOptions)` gets nil at once when there is
  /// none. Without that call, as in SwiftUI, it takes up to 1.5 seconds after the
  /// first screen, or 2.5 when the SDK still waits for the account's settings.
  /// Otherwise this does not return in a process that never shows a screen, unless
  /// the caller's task is cancelled; then it is nil.
  public func getInitialLink() async -> AdtoLinkClick? {
    guard isStarted else { return nil }
    return await answer(from: line) { $0.core.slots.links.initialLink($1) }
  }

  /// A link the user tapped inside the app: counted as an open, not as a click.
  /// Nil if it is not an AdTo link. A `linkClicks` stream that is open then gives it too, with
  /// `inApp` set: open its screen in one of the two places only.
  ///
  /// Before the first screen it waits for that. In a process that never shows one it
  /// does not return, unless the caller's task is cancelled; then it is nil. At most 50
  /// links wait for the first screen or for the account's settings: a newer one takes the
  /// place of the oldest, for which this then answers nil although it is an AdTo link.
  public func handleUrl(_ url: URL) async -> AdtoLinkClick? {
    guard isStarted else { return nil }
    let url = url.absoluteString
    return await answer(from: line) { $0.core.handleUrl(url, $1) }
  }

  // MARK: - The install

  /// The server's answer about this install, with the deferred link if there is
  /// one. A new stream first gets the current answer.
  ///
  /// Read each stream in one loop until its task is cancelled. A stream that you
  /// keep but no longer read is still a listener and collects all later answers.
  public var installs: AsyncStream<AdtoInstall> {
    let (id, stream) = line.installListeners.add()
    line.post { $0.core.installListenerAdded(id) }
    return stream
  }

  /// The last answer of `installs` in this launch, or nil when there was none yet. In a later
  /// launch ask `getAttributionData`.
  public var currentInstall: AdtoInstall? {
    get async { await result(on: line) { $0.core.lastInstall } }
  }

  /// The install's attribution, from memory or the server. Nil if the server
  /// knows no install. While collection is off the server is not asked, so it is
  /// nil unless this launch has the answer already. It does not wait for the
  /// registration: until the install is registered this is nil, or the answer about
  /// an earlier install on this phone. At the first launch use `installs`. Throws `AdtoError`, or
  /// `CancellationError` when the caller's task is cancelled.
  public func getAttributionData() async throws -> AdtoInstall? {
    try requireStart()
    return try await reply(from: line) { $0.core.slots.insight.attribution($1) }
  }

  // MARK: - Links the app makes

  /// Makes a link. The app's key needs the right to do this, which is off
  /// unless the account turned it on; without it this throws an `AdtoError` with
  /// `statusCode` 403. Throws `CancellationError` when the caller's task is
  /// cancelled; the link can have been made then.
  public func createLink(_ request: AdtoLinkRequest) async throws -> AdtoLink {
    try requireStart()
    return try await reply(from: line) { $0.core.slots.linkApi.createLink(request, $1) }
  }

  /// The customer's own link for inviting others. Each customer has one: the
  /// campaign is used only when the first call makes it. Throws `AdtoError`, or
  /// `CancellationError` when the caller's task is cancelled.
  public func createReferralLink(customerId: String, campaign: String? = nil) async throws -> AdtoLink {
    try requireStart()
    return try await reply(from: line) {
      $0.core.slots.linkApi.createReferralLink(customerID: customerId, campaign: campaign, $1)
    }
  }

  /// Reads where a link leads, without counting a click. Throws `AdtoError`, or
  /// `CancellationError` when the caller's task is cancelled.
  public func resolveLink(username: String, slug: String) async throws -> AdtoLinkResolution {
    try requireStart()
    return try await reply(from: line) { $0.core.slots.linkApi.resolveLink(username: username, slug: slug, $1) }
  }

  // MARK: - Diagnostics

  /// What is set up wrongly: start errors, key, bundle id, URL schemes, link domains.
  ///
  /// Sends nothing, so it works with collection off too. It compares the app with the
  /// settings that the SDK last got from the server, and says so when there are none:
  /// the SDK asks for them after the first screen. When they are on their way this
  /// waits for them, up to 2.5 seconds.
  public func diagnostics() async -> AdtoDiagnostics {
    await answer(from: line) { $0.core.diagnostics($1) }
      ?? AdtoDiagnostics(startErrors: [], warnings: ["The check was cancelled."])
  }
}

#if canImport(UIKit)
@available(iOSApplicationExtension, unavailable)
extension Adto {
  /// The SDK. There is one in every app.
  public static let shared = Adto(line: AdtoLine(seams: .system), starts: SystemAppStarts())
}
#endif
