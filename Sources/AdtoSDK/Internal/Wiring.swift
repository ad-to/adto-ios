/// Which object is behind each slot. A new part of the SDK replaces one line
/// here; tests put their own objects in.
struct Wiring: Sendable {
  var slots: @Sendable (Core) -> Slots

  static let complete = Wiring { core in
    Slots(
      install: InstallRegistrar(core),
      claims: LateClaims(core),
      links: LinkPipeline(core, reports: ServerLinkReports(core)),
      linkApi: LinkApi(core),
      telemetry: Telemetry(core),
      insight: Insight(core)
    )
  }
}
