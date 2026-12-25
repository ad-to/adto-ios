extension Core {
  /// How long a batch waits for the device id, and then goes without.
  static let deviceIDWaitMs: Int64 = 3_000

  /// Sends one batch of the queue, for the consent generation in which it was
  /// taken from it.
  func sendEvents(_ events: [JsonObject], generation: Int) -> Job<BatchOutcome> {
    let line = line
    return {
      let install = await line.run { $0.core.slots.install.beforeEvents(generation: generation) }
      await install()
      let id = await line.run { $0.core.device.deviceID(generation: generation) }
      let deviceID = await line.seams.within(Self.deviceIDWaitMs, id)
      let call = ApiCall(
        method: .post, path: "/api/v1/events",
        body: { core in
          [
            "device_id": Json(deviceID),
            "install_id": Json(core.state.installID),
            "events": .array(events.map { .object(core.serverClock.eventToSend($0)) }),
          ]
        },
        // The queue sends them again, on the time that a refusal has told.
        origin: .sdk(generation: generation), isSentAgain: false)
      guard let response = try? await ApiClient(line).send(call) else { return .keep }
      return await line.run { $0.core.batchEnded(response, generation: generation) }
    }
  }

  private func batchEnded(_ response: HttpResponse, generation: Int) -> BatchOutcome {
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
    if answer?["action"]?.string == "reregister" { slots.install.recover() }
    // The connection works, so a failed install can be tried again.
    if state.installID == nil { slots.install.retry(force: true) }
    return .accepted
  }
}
