extension Core {
  /// Tells the server that the phone was active today, once per day. The server
  /// counts days in UTC on its own clock.
  func pingOncePerDay() {
    guard state.pingDay != IsoTime.day(ms: serverClock.nowMs) else { return }
    let generation = generation
    let deviceID = device.deviceID(generation: generation)
    let appInfo = device.appInfo(generation: generation)
    start { line in
      // Also nil when the app does not let the SDK collect it.
      guard let deviceID = await deviceID() else { return }
      let version = await line.seams.within(InstallReads.appInfoLimitMs, appInfo)?.version
      let call = ApiCall(
        method: .post, path: "/api/v1/device-ping",
        body: { _ in
          ["device_id": .string(deviceID), "app_version": Json(version), "os": .string("ios")]
        },
        // The next launch sends it again.
        origin: .sdk(generation: generation), isSentAgain: false)
      guard let response = try? await ApiClient(line).send(call), (200..<300).contains(response.status) else { return }
      // Read after the answer, which may be the first to tell the server's time.
      await line.run { $0.core.state.setPingDay(IsoTime.day(ms: $0.core.serverClock.nowMs)) }
    }
  }
}
