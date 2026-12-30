/// What the pasteboard and Apple Ads know about the install. It goes with the
/// registration when it is there in time, and else as a claim after it.
final class LateClaims: ClaimsSlot {
  /// The install does not wait longer for the paste question. The question stays, and
  /// a later answer is claimed.
  static let pasteboardLimitMs: Int64 = 6_000
  static let tokenLimitMs: Int64 = 500
  static let timeoutMs: Int64 = 15_000

  /// The pasteboard is read once per process, or once more after a no and a yes.
  private enum Pasteboard {
    case unread
    case reading
    /// With the link that is still of use.
    case read(CopiedLink?)
  }

  private unowned let core: Core
  private var pasteboard = Pasteboard.unread
  /// The try that waits for the pasteboard.
  private var waiting: Answer<Void>?
  /// What the last try took with it.
  private var sent = (link: false, token: false)
  /// Whether an earlier try of this install went without the token it wanted.
  private var wasOwed = false

  init(_ core: Core) {
    self.core = core
  }

  // MARK: - The slot

  func signals(isRecovery: Bool, isFirstTry: Bool, generation: Int) -> Job<InstallSignals> {
    // A no came since the try began. A read under it gives nothing, and the try after a
    // yes would take that for the answer.
    guard core.canSend(generation) else { return { InstallSignals() } }
    let readToken = token(isLate: !isFirstTry, generation)
    let waitForPasteboard = pasteboardWait(isRecovery: isRecovery, generation: generation)
    let line = core.line
    return {
      async let token = readToken()
      await waitForPasteboard()
      let found = await token
      return await line.run {
        $0.core.claims?.collect(token: found, isRecovery: isRecovery, generation: generation) ?? InstallSignals()
      }
    }
  }

  private func collect(token: String?, isRecovery: Bool, generation: Int) -> InstallSignals {
    guard core.canSend(generation) else { return InstallSignals() }
    let signals = InstallSignals(pasteboardLink: isRecovery ? nil : link?.url, appleAdsToken: token)
    sent = (signals.pasteboardLink != nil, token != nil)
    // Saved before the request, whose answer may never come.
    wasOwed = core.registrar?.store.current?.isAppleAdsOwed ?? false
    if token == nil, wantsToken, !wasOwed { core.registrar?.store.change { $0.isAppleAdsOwed = true } }
    return signals
  }

  func afterRegistered(_ install: AdtoInstall, generation: Int) {
    // A repeated answer is the one to an earlier request, and the server has not
    // looked at what came with this one.
    let isTaken = !install.replayed
    if isTaken {
      if sent.token { appleAdsClaimed() }
    } else if core.registrar?.store.current?.isAppleAdsOwed != wasOwed {
      // What that earlier request lacked counts: nothing when an older version made it.
      core.registrar?.store.change { [wasOwed] in $0.isAppleAdsOwed = wasOwed }
    }
    guard let link else { return }
    if sent.link, isTaken || install.isFromPasteboard {
      pasteboard = .read(nil)
      if install.isFromPasteboard { clear(link, generation: generation) }
    } else {
      claimLink(generation)
    }
  }

  func lateClaimAtStart(generation: Int) {
    guard let registrar = core.registrar, registrar.isChecked, let state = registrar.store.current,
      state.status == .tracked,
      // An app that names the token claims it until the server has it. When it is on by
      // default, only for an install that was registered without the one it wanted: those
      // from before that default stay as they are.
      core.config?.appleAdsSetting == nil ? state.isAppleAdsOwed : !state.isAppleAdsClaimed
    else { return }
    let readToken = token(isLate: true, generation)
    core.start { line in
      guard let token = await readToken() else { return }
      await line.run {
        $0.core.claims?.claim(
          ["claim_source": .string("late_referrer"), "asa_token": .string(token)], generation: generation
        ) { core, _ in core.claims?.appleAdsClaimed() }
      }
    }
  }

  /// What was read is forgotten. The read itself ends with the other waits.
  func collectionOff() {
    pasteboard = .unread
    waiting?.give(())
  }

  // MARK: - Apple Ads

  /// The app decides first, then the account, and else it is on.
  private var wantsToken: Bool {
    guard let config = core.config else { return false }
    return config.appleAdsSetting ?? core.serverSettings.current?.appleAdsToken ?? true
  }

  /// - Parameter isLate: every read but that of a new install's first try.
  private func token(isLate: Bool, _ generation: Int) -> Job<String?> {
    guard wantsToken else { return { nil } }
    let line = core.line
    // Where a read resets conversion values, a late one needs an app that asks for it.
    let mustBeHarmless = isLate && core.config?.appleAdsSetting == nil
    return {
      await line.seams.within(Self.tokenLimitMs) {
        await line.read(generation: generation) {
          let device = line.seams.device
          if mustBeHarmless, Self.tokenResetsConversionValues(on: await device.osVersion()) { return nil }
          return await device.appleAdsToken()
        }
      }
    }
  }

  /// Whether a read of the token resets the SKAdNetwork 4 conversion values that the app has
  /// set before. Kochava and Singular found it in August 2023; Apple says iOS 16.6 fixes it.
  /// Conversion values of that kind exist from iOS 16.1. A version that could not be read
  /// counts as one that does.
  static func tokenResetsConversionValues(on osVersion: String?) -> Bool {
    guard let osVersion else { return true }
    let parts = osVersion.split(separator: ".").map { Int($0) }
    guard parts.count > 1, parts[0] == 16, let minor = parts[1] else { return false }
    return 1..<6 ~= minor
  }

  private func appleAdsClaimed() {
    core.registrar?.store.change {
      $0.isAppleAdsClaimed = true
      $0.isAppleAdsOwed = false
    }
  }

  // MARK: - The pasteboard

  /// Set until the link was sent or is of no more use.
  private var link: CopiedLink? {
    if case .read(let link) = pasteboard { link } else { nil }
  }

  /// The app decides first, then the account, and else it is read.
  private var mayReadPasteboard: Bool {
    core.config?.pasteboardSetting ?? core.serverSettings.current?.readClipboardOnInstall ?? true
  }

  /// Starts the read if there was none. The job ends with it or when the time is over. A
  /// later try does not wait again: the first one has done that.
  private func pasteboardWait(isRecovery: Bool, generation: Int) -> Job<Void> {
    guard !isRecovery, case .unread = pasteboard, mayReadPasteboard else { return {} }
    pasteboard = .reading
    core.start { line in
      let copied = await PasteboardGate.read(line, generation: generation)
      await line.run { $0.core.claims?.pasteboardWasRead(copied, generation: generation) }
    }
    let end = Answer<Void>()
    waiting = end
    let limit = core.seams.scheduler.after(Self.pasteboardLimitMs) { end.give(()) }
    return {
      await end.value()
      limit.cancel()
    }
  }

  private func pasteboardWasRead(_ copied: CopiedLink?, generation: Int) {
    // After a no it is forgotten, and a yes has started a read of its own.
    guard core.canSend(generation) else { return }
    pasteboard = .read(copied.flatMap { PasteboardGate.accepts($0.url, core.urlParser) ? $0 : nil })
    waiting?.give(())
    claimLink(generation)
  }

  /// Sends the link when it came too late for the registration. While that still runs,
  /// `afterRegistered` does it.
  private func claimLink(_ generation: Int) {
    guard let link, registeredID != nil else { return }
    pasteboard = .read(nil)
    claim(["claim_source": .string("clipboard"), "clipboard_url": .string(link.url)], generation: generation) {
      core, install in
      if install?.isUpgraded == true { core.claims?.clear(link, generation: generation) }
    }
  }

  /// The server has used the link, so it has no other use on the pasteboard.
  private func clear(_ link: CopiedLink, generation: Int) {
    core.start { await PasteboardGate.clear(link, $0, generation: generation) }
  }

  // MARK: - The request

  /// The install that counts now, once the server has it. Only from the record of the
  /// registration: `Core.installID` can also be one that `getAttributionData` was told,
  /// and nothing that this phone knows belongs to that. Nor to one that a backup may have
  /// brought here.
  private var registeredID: String? {
    guard let registrar = core.registrar, registrar.isChecked, let state = registrar.store.current,
      state.status == .tracked
    else { return nil }
    return state.installID
  }

  /// Sends what is known now about an install that is registered. An answer counts
  /// after a no too.
  ///
  /// - Parameter next: runs when the server has answered for good, also when it does not
  ///   know the install and so says nothing about it. Until then the signal is open.
  private func claim(
    _ signal: JsonObject, generation: Int, then next: @escaping @Sendable (Core, AdtoInstall?) -> Void
  ) {
    guard let id = registeredID else { return }
    core.start { line in
      let call = ApiCall(
        method: .post, path: "/api/v1/app-installs/\(UrlText.component(id))/claim", body: { _ in signal },
        origin: .sdk(generation: generation), timeoutMs: Self.timeoutMs, isWanted: { $0.claims?.registeredID == id })
      // An answer without the server's id is from something in between.
      guard let response = try? await ApiClient(line).send(call), response.headers["x-request-id"] != nil,
        (200..<300).contains(response.status) || response.status == 404
      else { return line.seams.log.debug("The server has not taken what came late about the install") }
      let install = response.status == 404 ? nil : Json(response.body)?.object.map { AdtoInstall($0) }
      await line.run { line in
        // Another one may have taken its place since, and this says nothing about it.
        guard line.core.claims?.registeredID == id else { return }
        next(line.core, install)
        if let install, install.isUpgraded { line.core.publish(install) }
      }
    }
  }
}

extension AdtoInstall {
  fileprivate var isFromPasteboard: Bool { matchSource == "clipboard" }
  /// A late signal changed the answer.
  fileprivate var isUpgraded: Bool { claim == "upgraded" }
}

extension Core {
  /// This part itself, for its own jobs.
  fileprivate var claims: LateClaims? { slots.claims as? LateClaims }
}
