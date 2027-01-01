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
  /// Whether the last try took the link with it.
  private var sentLink = false

  init(_ core: Core) {
    self.core = core
  }

  // MARK: - The slot

  func signals(for state: InstallState, generation: Int) -> Job<InstallSignals> {
    // A no came since the try began. A read under it gives nothing, and the try after a
    // yes would take that for the answer.
    guard core.canSend(generation) else { return { InstallSignals() } }
    let isRecovery = state.recoveredFrom != nil
    // Decided once for the try: settings that come meanwhile can take the token away
    // (`InstallRegistrar.take`), never ask for one that was not read.
    let wantsToken = core.wantsAppleAdsToken
    let readToken = token(for: state, generation)
    let waitForPasteboard = pasteboardWait(isRecovery: isRecovery, generation: generation)
    let line = core.line
    return {
      async let token = readToken()
      await waitForPasteboard()
      let found = await token
      return await line.run {
        let signals = InstallSignals(appleAdsToken: found, isAppleAdsWanted: wantsToken)
        return $0.core.claims?.addLink(to: signals, isRecovery: isRecovery, generation: generation) ?? signals
      }
    }
  }

  private func addLink(to signals: InstallSignals, isRecovery: Bool, generation: Int) -> InstallSignals {
    guard core.canSend(generation) else { return InstallSignals() }
    var signals = signals
    signals.pasteboardLink = isRecovery ? nil : link?.url
    sentLink = signals.pasteboardLink != nil
    return signals
  }

  func afterRegistered(_ install: AdtoInstall, generation: Int) {
    // A repeated answer is the one to an earlier request, and the server has not
    // looked at what came with this one.
    let isTaken = !install.replayed
    guard let link else { return }
    if sentLink, isTaken || install.isFromPasteboard {
      pasteboard = .read(nil)
      if install.isFromPasteboard { clear(link, generation: generation) }
    } else {
      claimLink(generation)
    }
  }

  func lateClaimAtStart(generation: Int) {
    guard let registrar = core.registrar, registrar.isChecked, let state = registrar.store.current,
      state.status == .tracked, mayClaimToken
    else { return }
    let readToken = token(for: state, generation)
    core.start { line in
      guard let token = await readToken() else { return }
      await line.run {
        guard $0.core.registrar?.store.current?.attemptID == state.attemptID else { return }
        $0.core.claims?.claim(
          ["claim_source": .string("late_referrer"), "asa_token": .string(token)], generation: generation,
          isWanted: { $0.registrar?.store.current?.attemptID == state.attemptID && $0.claims?.mayClaimToken == true }
        ) { core, _ in
          guard core.registrar?.store.current?.attemptID == state.attemptID else { return }
          core.claims?.appleAdsClaimed()
        }
      }
    }
  }

  /// What was read is forgotten. The read itself ends with the other waits.
  func collectionOff() {
    pasteboard = .unread
    waiting?.give(())
  }

  // MARK: - Apple Ads

  /// Whether the install that counts now still has to send its token. An app that names the
  /// token claims it until the server has it. By default only a new install that owes it
  /// does. Asked again before the request: the switch can have gone off during the read, and
  /// another install can have taken the place of this one.
  private var mayClaimToken: Bool {
    guard core.wantsAppleAdsToken, let state = core.registrar?.store.current else { return false }
    return core.config?.appleAdsSetting == nil ? state.isAppleAdsOwed : !state.isAppleAdsClaimed
  }

  /// By default only for an install with the mark: a phone that had the app before sends
  /// nothing. An app that names the token gets it for every install.
  private func token(for state: InstallState, _ generation: Int) -> Job<String?> {
    let isDefault = core.config?.appleAdsSetting == nil
    guard core.wantsAppleAdsToken, !isDefault || state.isAppleAdsOwed else { return { nil } }
    let line = core.line
    // Where a read resets conversion values, only the first try comes before another part of
    // the app has set some. A later read needs an app that asks for it.
    let mustBeHarmless = isDefault && !(state.status == .pending && state.attempt == 1)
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
  /// Conversion values of that kind exist from iOS 16.1. A version that can't be read counts
  /// as one that does.
  static func tokenResetsConversionValues(on osVersion: String?) -> Bool {
    let parts = osVersion?.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) } ?? []
    guard let major = parts.first, let major, !parts.contains(nil) else { return true }
    guard major == 16 else { return false }
    guard parts.count > 1, let minor = parts[1] else { return true }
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
    _ signal: JsonObject, generation: Int, isWanted: @escaping @Sendable (Core) -> Bool = { _ in true },
    then next: @escaping @Sendable (Core, AdtoInstall?) -> Void
  ) {
    guard let id = registeredID else { return }
    core.start { line in
      let call = ApiCall(
        method: .post, path: "/api/v1/app-installs/\(UrlText.component(id))/claim", body: { _ in signal },
        origin: .sdk(generation: generation), timeoutMs: Self.timeoutMs,
        isWanted: { $0.claims?.registeredID == id && isWanted($0) })
      guard let response = try? await ApiClient(line).send(call), let verdict = Verdict(response) else {
        return line.seams.log.debug("The server has not taken what came late about the install")
      }
      let install = verdict.install
      await line.run { line in
        // Another one may have taken its place since, and this says nothing about it.
        guard line.core.claims?.registeredID == id else { return }
        next(line.core, install)
        if let install, install.isUpgraded { line.core.publish(install) }
      }
    }
  }
}

/// What the server says to a claim, for good. Any other answer leaves the signal open.
private struct Verdict {
  /// Nil when the server does not know the install.
  let install: AdtoInstall?

  /// An answer without the server's id is from something in between. So is a yes that names
  /// no install: the server always names it.
  init?(_ response: HttpResponse) {
    guard response.headers["x-request-id"] != nil else { return nil }
    if response.status == 404 {
      install = nil
      return
    }
    guard (200..<300).contains(response.status), let json = Json(response.body)?.object,
      let id = json["install_id"]?.string, !id.allSatisfy(\.isWhitespace)
    else { return nil }
    install = AdtoInstall(json)
  }
}

extension AdtoInstall {
  fileprivate var isFromPasteboard: Bool { matchSource == "clipboard" }
  /// A late signal changed the answer.
  fileprivate var isUpgraded: Bool { claim == "upgraded" }
}

extension Core {
  /// The app decides about the Apple Ads token first, then the account, and else it is on.
  var wantsAppleAdsToken: Bool {
    guard let config else { return false }
    return config.appleAdsSetting ?? serverSettings.current?.appleAdsToken ?? true
  }

  /// This part itself, for its own jobs.
  fileprivate var claims: LateClaims? { slots.claims as? LateClaims }
}
