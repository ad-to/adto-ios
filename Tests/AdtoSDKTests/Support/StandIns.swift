import Foundation

@testable import AdtoSDK

/// Small parts behind the slots, for the tests of what `Core` gives them:
/// consent, the state, the queue and the starts. They do the least that shows a
/// broken rule on the wire.
extension Wiring {
  static let standIns = Wiring { core in
    Slots(
      install: StandInInstall(core), links: LinkPipeline(core, reports: StandInLinkReports(core)),
      telemetry: StandInTelemetry(core))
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

/// Tells the server the slug of each link, and asks it where the link leads.
final class StandInLinkReports: LinkReports {
  private unowned let core: Core
  init(_ core: Core) { self.core = core }

  func report(_ link: NamedLink, generation: Int) {
    let arrival = link.arrival
    core.state.setLastOpen(LastOpen(slug: link.name.slug, openedAtMs: arrival.receivedAtMs))
    for path in arrival.source == .inApp ? ["app-opens"] : ["clicks", "app-opens"] {
      core.start { line in
        let call = ApiCall(
          method: .post, path: "/api/v1/\(path)", body: { _ in ["slug": .string(link.name.slug)] },
          origin: .sdk(generation: generation))
        _ = try? await ApiClient(line).send(call)
      }
    }
  }

  func resolution(of name: LinkName, timeoutMs: Int64, generation: Int) -> Job<AdtoLinkResolution?> {
    let line = core.line
    return {
      let call = ApiCall(
        method: .get, path: "/api/v1/resolve/\(name.username)/\(name.slug)", origin: .sdk(generation: generation),
        timeoutMs: timeoutMs, isSigned: false)
      return try? await ApiClient(line).model(call, failure: "Failed", AdtoLinkResolution.init)
    }
  }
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
