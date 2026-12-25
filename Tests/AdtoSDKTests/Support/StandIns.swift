import Foundation

@testable import AdtoSDK

/// Small parts behind the slots, for the tests of what `Core` gives them:
/// consent, the state, the queue and the starts. They do the least that shows a
/// broken rule on the wire.
extension Wiring {
  static let standIns = Wiring { core in
    Slots(install: StandInInstall(core), links: StandInLinks(core), telemetry: StandInTelemetry(core))
  }
}

/// Registers an install that has no id yet, with one request.
final class StandInInstall: InstallSlot {
  private unowned let core: Core
  private var isTrying = false
  private(set) var registeredThisProcess = false
  private var waiting: [Answer<Void>] = []
  init(_ core: Core) { self.core = core }

  func collectionOn(_ cause: CollectionCause) {
    guard core.state.installID == nil, !isTrying else { return }
    isTrying = true
    let generation = core.generation
    core.start { line in
      let call = ApiCall(
        method: .post, path: "/api/v1/app-installs", body: { _ in ["install_attempt_id": .string("a")] },
        origin: .sdk(generation: generation))
      let json = try? await ApiClient(line).json(call, failure: "Failed")
      await line.run { ($0.core.slots.install as? StandInInstall)?.ended(json?.object?["install_id"]?.string) }
    }
  }

  private func ended(_ id: String?) {
    isTrying = false
    if let id {
      core.state.setInstallID(id)
      registeredThisProcess = true
    }
    for answer in waiting { answer.give(()) }
    waiting = []
  }

  func collectionOff() {}
  func foreground() {}
  var installID: String? { core.state.installID }
  func registeredBefore() -> Job<Bool> {
    let isRegistered = installID != nil
    return { isRegistered }
  }
  func retry(force: Bool) {}
  func recover(_ refusedID: String) {}
  func beforeEvents(generation: Int) -> Job<Void> {
    guard isTrying else { return {} }
    let answer = Answer<Void>()
    waiting.append(answer)
    return { await answer.value() }
  }
}

/// Gives every link to the listeners and reports it as an open.
final class StandInLinks: LinkSlot {
  private unowned let core: Core
  private var isReady = false
  private var early: [LinkArrival] = []
  init(_ core: Core) { self.core = core }

  func arrive(_ link: LinkArrival) {
    guard isReady else { return early.append(link) }
    let slug = URL(string: link.url)?.lastPathComponent ?? ""
    core.line.linkListeners.send(
      AdtoLinkClick(
        originalUrl: link.url, slug: slug, username: "u", receivedAt: IsoTime.date(ms: link.receivedAtMs),
        inApp: link.source == .inApp))
    guard core.isEnabled, link.number > core.discardReportsThrough else { return }
    let generation = core.generation
    core.start { line in
      let call = ApiCall(
        method: .post, path: "/api/v1/app-opens", body: { _ in ["slug": .string(slug)] },
        origin: .sdk(generation: generation))
      _ = try? await ApiClient(line).send(call)
    }
  }

  func handleUrl(_ link: LinkArrival, _ answer: Answer<AdtoLinkClick>) {
    arrive(link)
    answer.give(nil)
  }
  func sceneConnected() {}
  func linksReady() {
    isReady = true
    for link in early { arrive(link) }
    early = []
  }
  func collectionOn(_ cause: CollectionCause) {}
  func collectionOff() {}
  func listenerAdded(_ id: Listeners<AdtoLinkClick>.ID) {}
  func initialLink(_ answer: Answer<AdtoLinkClick>) { answer.give(nil) }
}

/// Queues what the app reports.
final class StandInTelemetry: TelemetrySlot {
  private unowned let core: Core
  init(_ core: Core) { self.core = core }

  func identify(_ user: AdtoUser) {
    let isRepeat = !core.isEnabled && core.state.customerID == user.customerId
    core.state.setCustomer(user.customerId, identifyKey: core.isEnabled ? user.customerId : nil)
    core.record(
      ["type": .string("identify"), "customer_id": .string(user.customerId), "name": Json(user.name)],
      unlessRepeated: isRepeat)
  }
  func logout(_ done: Answer<Void>) { core.flush(done) }
  func trackEvent(_ name: String, data: [String: AdtoValue]) { record("custom", name) }
  func trackConversion(_ conversion: AdtoConversion) { record("conversion", "purchase") }
  func trackScreenView(_ name: String, params: [String: AdtoValue]) { record("screen_view", name) }
  func sendBatch(_ events: [JsonObject], generation: Int) -> Job<BatchOutcome> {
    core.sendEvents(events, generation: generation)
  }
  func collectionOff() {}

  private func record(_ type: String, _ name: String) {
    core.record(["type": .string(type), "event_name": .string(name)])
  }
}
