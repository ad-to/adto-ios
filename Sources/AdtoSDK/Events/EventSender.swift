extension Core {
  /// How long a batch waits for the install at most, and then goes without its id.
  /// The install part has its own, shorter limits. This one is for when it never
  /// answers: no event would leave any more, and `flush` would not return.
  static let installWaitMs: Int64 = 45_000
  /// How long a batch waits for the device id, and then goes without.
  static let deviceIDWaitMs: Int64 = 1_500

  /// Sends one batch of the queue, for the consent generation in which it was
  /// taken from it.
  func sendEvents(_ events: [JsonObject], generation: Int) -> Job<BatchOutcome> {
    let line = line
    return {
      // In a start in the background no install is on its way.
      let install = await line.run { line in
        line.core.isCollecting ? line.core.slots.install.beforeEvents(generation: generation) : nil
      }
      var isInstallStuck = false
      if let install {
        let end: Void? = await line.seams.within(Self.installWaitMs) {
          await line.read(generation: generation) { await install() }
        }
        isInstallStuck = end == nil
      }
      let id = await line.run { $0.core.device.deviceID(generation: generation) }
      let deviceID = await line.seams.within(Self.deviceIDWaitMs, id)
      let sentInstallID = Locked(String?.none)
      let call = ApiCall(
        method: .post, path: "/api/v1/events",
        body: { core in
          let installID = core.installID
          sentInstallID.withLock { $0 = installID }
          return [
            "device_id": Json(deviceID),
            "install_id": Json(installID),
            "events": .array(events.map { .object(core.serverClock.eventToSend($0)) }),
          ]
        },
        // The queue sends them again, on the time that a refusal has told.
        origin: .sdk(generation: generation), isSentAgain: false)
      guard let response = try? await ApiClient(line).send(call) else { return .keep }
      let installID = sentInstallID.withLock { $0 }
      return await line.run { [isInstallStuck] line in
        line.core.batchEnded(
          response, installID: installID, isInstallStuck: isInstallStuck, generation: generation)
      }
    }
  }

  /// - Parameter sentID: the install that the batch named. There can be another one
  ///   by now.
  /// - Parameter isInstallStuck: the batch gave up its wait for the install, whose
  ///   try may still be running. Then there is nothing to try again.
  private func batchEnded(
    _ response: HttpResponse, installID sentID: String?, isInstallStuck: Bool, generation: Int
  ) -> BatchOutcome {
    // The sign-in page of a Wi-Fi network has not taken them, and its no is not AdTo's.
    guard response.headers["x-request-id"] != nil else { return .keep }
    guard (200..<300).contains(response.status) else {
      guard RetryPolicy.dropsEvents(status: response.status) else { return .keep }
      seams.log.debug("The server refused a batch of events for good (HTTP \(response.status))")
      return .refused
    }
    guard canSend(generation) else { return .accepted }
    let answer = Json(response.body)?.object
    if let refused = answer?["rejected"]?.array, !refused.isEmpty {
      // Not why: the reason can quote what the app sent.
      seams.log.debug("The server refused \(refused.count) events of a batch")
    }
    guard isCollecting else { return .accepted }
    if let sentID {
      if answer?["action"]?.string == "reregister" { slots.install.recover(sentID) }
    } else if installID == nil, !isInstallStuck {
      // The connection works, so a failed install can be tried again.
      slots.install.retry(force: true)
    }
    return .accepted
  }
}
