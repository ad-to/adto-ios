/// Tells the server which links opened the app, and asks it where they lead.
final class ServerLinkReports: LinkReports {
  /// How long a report waits for what the phone tells, and then goes without.
  static let readLimitMs: Int64 = 1_500

  private unowned let core: Core
  /// The opens that events could still name, by arrival number: the newest one, which they
  /// name now, and those that would follow if the server refuses it. Number 0 is the one
  /// from before.
  private(set) var opens: [(number: Int, open: LastOpen?)] = []
  /// The consent generation of `opens`. A no forgets them.
  private var opensGeneration: Int?

  init(_ core: Core) {
    self.core = core
  }

  func report(_ link: NamedLink, generation: Int) {
    let clickID = UrlParts(link.arrival.url)?.query("adto_click").flatMap { LastOpen.isClickID($0) ? $0 : nil }
    if link.arrival.source == .system { reportClick(link, clickID: clickID, generation: generation) }
    remember(
      LastOpen(
        slug: link.name.slug, clickID: clickID, openedAtMs: link.arrival.receivedAtMs,
        clockGapMs: core.serverClock.gapToRecordMs),
      number: link.arrival.number, generation: generation)
    reportOpen(link, clickID: clickID, generation: generation)
  }

  // MARK: - The click

  private func reportClick(_ link: NamedLink, clickID: String?, generation: Int) {
    let hasDeviceTier = core.config?.collectsDeviceTier ?? false
    let id = core.device.deviceID(generation: generation)
    let nowMs = core.seams.clock.wallMs()
    core.start { line in
      let device = line.seams.device
      async let deviceID = line.seams.within(Self.readLimitMs, id)
      async let osVersion = line.seams.within(Self.readLimitMs) {
        await line.read(generation: generation) { await device.osVersion() }
      }
      async let hardware = line.seams.within(Self.readLimitMs) {
        hasDeviceTier ? await line.read(generation: generation) { await device.hardware() } : nil
      }
      var body: JsonObject = await [
        "slug": .string(link.name.slug),
        "click_id": Json(clickID),
        "device_type": .string("mobile"),
        "platform": .string("ios"),
        "is_mobile_app": .bool(true),
        "session_id": .string("\(nowMs)_\(Int.random(in: 0...9_999))"),
        "language": Json(device.language()),
        "os_version": Json(osVersion),
        "device_id": Json(deviceID),
        "device_model": Json(hardware?.model),
        "client_click_time": .string(IsoTime.text(ms: link.arrival.receivedAtMs)),
        "metadata": .object([
          "sdk_version": .string(SDKVersion.current),
          "timestamp": .string(IsoTime.text(ms: nowMs)),
        ]),
      ]
      // The rest of the address stays on the phone.
      var parameters = JsonObject()
      for (key, value) in UrlParts(link.arrival.url)?.queryPairs ?? [] {
        if key.hasPrefix("utm_") { body[key] = .string(value) }
        if key.hasPrefix("adto_") { parameters[key] = .string(value) }
      }
      if !parameters.pairs.isEmpty { body["link_params"] = .object(parameters) }
      let click = body
      let call = ApiCall(
        method: .post, path: "/api/v1/clicks", body: { _ in click }, origin: .sdk(generation: generation))
      guard let response = try? await ApiClient(line).send(call), response.status != 200 else { return }
      line.seams.log.debug("The server did not take the click of a link (HTTP \(response.status))")
    }
  }

  // MARK: - The open

  private func reportOpen(_ link: NamedLink, clickID: String?, generation: Int) {
    let number = link.arrival.number
    let id = core.device.deviceID(generation: generation)
    let appInfo = core.device.appInfo(generation: generation)
    let savedInstallID = core.savedInstallID(generation: generation)
    core.start { line in
      async let deviceID = line.seams.within(Self.readLimitMs, id)
      async let version = line.seams.within(Self.readLimitMs, appInfo)?.version
      async let earlyInstallID = savedInstallID()
      let (sentDeviceID, appVersion, sentInstallID) = await (deviceID, version, earlyInstallID)
      let call = ApiCall(
        method: .post, path: "/api/v1/app-opens",
        body: { core in
          [
            "click_id": Json(clickID),
            "username": .string(link.name.username),
            "slug": .string(link.name.slug),
            "app_version": Json(appVersion) ?? .null,
            "os": .string("ios"),
            "device_id": Json(sentDeviceID),
            "install_id": Json(core.isInstallFileChecked ? core.installID : sentInstallID),
          ]
        },
        origin: .sdk(generation: generation))
      let response = try? await ApiClient(line).send(call)
      if let response, response.status != 200 {
        line.seams.log.debug("The server did not take the open of a link (HTTP \(response.status))")
      }
      // A page of something in between says nothing about the link.
      let isRefused = response.map { [404, 410].contains($0.status) && $0.headers["x-request-id"] != nil } ?? false
      await line.run {
        $0.core.linkReports?.answered(number: number, isRefused: isRefused, generation: generation)
      }
    }
  }

  /// Saves the open before it is sent, so that an event right after the link names it.
  private func remember(_ open: LastOpen, number: Int, generation: Int) {
    if generation != opensGeneration {
      opens = [(0, core.state.lastOpen)]
      opensGeneration = generation
    }
    // A link whose account had to be looked up can come after a newer one.
    let place = opens.firstIndex { $0.number > number } ?? opens.endIndex
    opens.insert((number, open), at: place)
    saveNewest()
  }

  /// A refused link is not live, so it opened nothing that counts, and the open before it
  /// stands again. Any other end is final: no refusal can bring back an older open.
  private func answered(number: Int, isRefused: Bool, generation: Int) {
    guard core.canSend(generation) else { return }
    opens.removeAll { isRefused ? $0.number == number : $0.number < number }
    if isRefused { saveNewest() }
  }

  private func saveNewest() {
    core.state.setLastOpen(opens.last?.open)
  }

  // MARK: - Where a link leads

  func resolution(of name: LinkName, timeoutMs: Int64, generation: Int) -> Job<AdtoLinkResolution?> {
    let line = core.line
    let call = ApiCall.resolve(name, origin: .sdk(generation: generation), timeoutMs: timeoutMs)
    return {
      try? await ApiClient(line).model(call, failure: "Failed to resolve link") { AdtoLinkResolution($0) }
    }
  }
}

extension ApiCall {
  /// Anyone may ask where a link leads, so nothing says who does.
  static func resolve(_ name: LinkName, origin: Origin, timeoutMs: Int64 = ApiCall.timeoutMs) -> ApiCall {
    ApiCall(
      method: .get, path: "/api/v1/resolve/\(UrlText.component(name.username))/\(UrlText.component(name.slug))",
      origin: origin, timeoutMs: timeoutMs, isSigned: false)
  }
}

extension Core {
  /// For jobs, which can't hold it.
  var linkReports: ServerLinkReports? {
    (slots.links as? LinkPipeline)?.reports as? ServerLinkReports
  }

  /// Whether the first try to register the install has looked at the file of the
  /// install. Until then the file and `installID` can be those of another phone, whose
  /// backup this one got.
  fileprivate var isInstallFileChecked: Bool {
    guard let registrar else { return true }
    return registrar.store.current != nil
  }

  /// For before that: the install id in the file, when the file is of this phone.
  fileprivate func savedInstallID(generation: Int) -> Job<String?> {
    // The phone is only asked when there is something to compare.
    guard !isInstallFileChecked, let saved = registrar?.store.saved(), saved.installID != nil else { return { nil } }
    let line = line
    return {
      let dates = await InstallReads.installDates(line, generation: generation)
      let isKnown = saved.documentsCreatedMs == nil || dates?.documentsCreatedMs != nil
      return isKnown && saved.isOfThisPhone(dates) ? saved.installID : nil
    }
  }
}
