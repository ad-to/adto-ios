import Foundation

@testable import AdtoSDK

extension Wiring {
  /// The real parts, with a small one for the reports of links.
  static let installAndStandIns = Wiring { core in
    Slots(
      install: InstallRegistrar(core), claims: LateClaims(core),
      links: LinkPipeline(core, reports: StandInLinkReports(core)), telemetry: Telemetry(core))
  }
}

/// What the late signals were asked, and what they answer. Its wiring has the real
/// install part.
final class FakeClaims: Sendable {
  private let state = Locked((entries: [String](), signals: InstallSignals()))
  /// The signals answer after `release`.
  let hold = Hold()

  init(isHeld: Bool = false) {
    if !isHeld { hold.release() }
  }

  /// In order: `signals`, `signals of a recovery`, `registered`, `late`, `off`.
  var entries: [String] { state.withLock { $0.entries } }
  func add(_ entry: String) { state.withLock { $0.entries.append(entry) } }

  var signals: InstallSignals {
    get { state.withLock { $0.signals } }
    set { state.withLock { $0.signals = newValue } }
  }

  var wiring: Wiring {
    Wiring { [self] core in
      Slots(
        install: InstallRegistrar(core), claims: Slot(self),
        links: LinkPipeline(core, reports: StandInLinkReports(core)), telemetry: Telemetry(core))
    }
  }

  private final class Slot: ClaimsSlot {
    let claims: FakeClaims
    init(_ claims: FakeClaims) { self.claims = claims }

    func signals(for state: InstallState, generation: Int) -> Job<InstallSignals> {
      claims.add(state.recoveredFrom != nil ? "signals of a recovery" : "signals")
      return { [claims] in
        await claims.hold.wait()
        return claims.signals
      }
    }
    func afterRegistered(_ install: AdtoInstall, generation: Int) { claims.add("registered") }
    func lateClaimAtStart(generation: Int) { claims.add("late") }
    func collectionOff() { claims.add("off") }
  }
}

extension FakeServer {
  static let installs = "/api/v1/app-installs"
  static let pings = "/api/v1/device-ping"

  /// The bodies of all requests that register the install.
  var installs: [JsonObject] { bodies(Self.installs) }
  /// More than one id would count one install several times.
  var attemptIDs: Set<String> { Set(installs.compactMap { $0["install_attempt_id"]?.string }) }
  var pings: [JsonObject] { bodies(Self.pings) }
  private func bodies(_ path: String) -> [JsonObject] { requests(to: path).compactMap { $0.body?.object } }
}

extension Harness {
  /// The file of the install as it is saved.
  var savedInstall: JsonObject? { disk[.install].flatMap { Json($0)?.object } }
  var savedState: JsonObject? { disk[.sdkState].flatMap { Json($0)?.object } }

  /// The settings of an earlier launch, so that nothing waits for them.
  func saveSettings(_ fields: JsonObject = [:]) {
    let owner = SdkSettingsStore.owner(of: Harness.config)
    var settings: JsonObject = ["cache_seconds": .int(3_600)]
    for (key, value) in fields.pairs { settings[key] = value }
    let file: JsonObject = [
      "fetched_at": .string(IsoTime.text(ms: time.wallMs())), "owner": .string(owner), "config": .object(settings),
    ]
    disk[.serverSettings] = Json.object(file).text
  }

  /// What the app hears about the install from now on.
  func listenForInstalls() -> Locked<[AdtoInstall]> {
    let heard = Locked([AdtoInstall]())
    let installs = adto.installs
    jobs.start {
      for await install in installs { heard.withLock { $0.append(install) } }
    }
    return heard
  }
}

/// The file of the install as an earlier launch left it.
enum SavedInstall {
  static let attemptID = "8b1e2b0a-7c1d-4f3e-9a2b-1c2d3e4f5a6b"

  static func text(_ status: String, agoMs: Int64, _ fields: JsonObject = [:], now: Int64 = 1_798_200_000_000) -> String
  {
    var json: JsonObject = [
      "v": .int(2), "status": .string(status), "install_attempt_id": .string(attemptID), "attempt": .int(1),
      "created_at": .string(IsoTime.text(ms: now - agoMs)), "attempted_at": .string(IsoTime.text(ms: now - agoMs)),
      "referrer_claimed": .bool(false), "referrer_launches": .int(0), "asa_claimed": .bool(false),
      "plugin_version": .string("1.5.2"),
    ]
    for (key, value) in fields.pairs { json[key] = value }
    return Json.object(json).text
  }
}
