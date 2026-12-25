import Foundation

@testable import AdtoSDK

/// What `Core` told the parts behind it, in order.
final class SlotLog: Sendable {
  private let state = Locked([String]())
  var entries: [String] { state.withLock { $0 } }
  func add(_ entry: String) { state.withLock { $0.append(entry) } }
  func empty() { state.withLock { $0 = [] } }

  /// Slots that only write here what they are told.
  var wiring: Wiring {
    Wiring { [self] _ in
      Slots(
        install: RecordingInstall(self), claims: NoClaims(), links: RecordingLinks(self),
        linkApi: RecordingLinkApi(self), telemetry: RecordingTelemetry(self), insight: RecordingInsight(self))
    }
  }
}

private final class RecordingInstall: InstallSlot {
  let log: SlotLog
  init(_ log: SlotLog) { self.log = log }

  func collectionOn(_ cause: CollectionCause) { log.add("on \(cause)") }
  func collectionOff() { log.add("off") }
  func foreground() { log.add("foreground") }
  var installID: String? { nil }
  var registeredThisProcess: Bool { false }
  func registeredBefore() -> Job<Bool> { { false } }
  func retry(force: Bool) {}
  func recover(_ refusedID: String) {}
  func beforeEvents(generation: Int) -> Job<Void> { {} }
}

private final class RecordingLinks: LinkSlot {
  let log: SlotLog
  init(_ log: SlotLog) { self.log = log }

  func arrive(_ link: LinkArrival) { log.add("link \(link.number) \(link.url)") }
  func handleUrl(_ link: LinkArrival, _ answer: Answer<AdtoLinkClick>) {
    log.add("handleUrl \(link.number) \(link.url)")
    answer.give(
      AdtoLinkClick(
        originalUrl: link.url, slug: "s", username: "u", receivedAt: IsoTime.date(ms: link.receivedAtMs), inApp: true))
  }
  func sceneConnected() { log.add("sceneConnected") }
  func linksReady() { log.add("linksReady") }
  func collectionOn(_ cause: CollectionCause) {}
  func collectionOff() {}
  func listenerAdded(_ id: Listeners<AdtoLinkClick>.ID) { log.add("listener \(id)") }
  /// Never answers, like a process that never shows a screen.
  func initialLink(_ answer: Answer<AdtoLinkClick>) { log.add("initialLink") }
}

private final class RecordingLinkApi: LinkApiSlot {
  let log: SlotLog
  init(_ log: SlotLog) { self.log = log }

  func createLink(_ request: AdtoLinkRequest, _ reply: Reply<AdtoLink>) {
    log.add("createLink \(request.slug)")
    reply.give(.failure(.network("offline")))
  }
  func createReferralLink(customerID: String, campaign: String?, _ reply: Reply<AdtoLink>) {
    log.add("createReferralLink \(customerID) \(campaign ?? "-")")
    reply.give(.failure(.network("offline")))
  }
  func resolveLink(username: String, slug: String, _ reply: Reply<AdtoLinkResolution>) {
    log.add("resolveLink \(username) \(slug)")
    reply.give(.failure(.network("offline")))
  }
}

private final class RecordingTelemetry: TelemetrySlot {
  let log: SlotLog
  init(_ log: SlotLog) { self.log = log }

  func identify(_ user: AdtoUser) { log.add("identify \(user.customerId)") }
  func logout(_ done: Answer<Void>) {
    log.add("logout")
    done.give(())
  }
  func trackEvent(_ name: String, data: [String: AdtoValue]) { log.add("event \(name)") }
  func trackConversion(_ conversion: AdtoConversion) { log.add("conversion \(conversion.revenue)") }
  func trackScreenView(_ name: String, params: [String: AdtoValue]) { log.add("screen \(name)") }
  func sendBatch(_ events: [JsonObject], generation: Int) -> Job<BatchOutcome> { { .keep } }
  func collectionOff() {}
}

private final class RecordingInsight: InsightSlot {
  let log: SlotLog
  init(_ log: SlotLog) { self.log = log }

  func diagnostics(_ answer: Answer<AdtoDiagnostics>) {
    log.add("diagnostics")
    answer.give(AdtoDiagnostics(startErrors: [], warnings: ["a warning"]))
  }
  func attribution(_ reply: Reply<AdtoInstall?>) {
    log.add("attribution")
    reply.give(.success(nil))
  }
}
