import Foundation

@testable import AdtoSDK

/// Small parts behind the slots, for the tests of what `Core` gives them:
/// consent, the state, the queue and the starts. They do the least that shows a
/// broken rule on the wire. Customers and events are the real part.
extension Wiring {
  static let standIns = Wiring { core in
    Slots(
      install: StandInInstall(core), links: LinkPipeline(core, reports: StandInLinkReports(core)),
      telemetry: Telemetry(core))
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
