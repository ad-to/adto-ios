/// Asks the server what it knows about this install. Beside the line.
struct AttributionRead: Sendable {
  let line: AdtoLine
  let generation: Int

  /// - Returns: nil when the server knows no install, when there is nothing to ask
  ///   it by, and after a no.
  func run() async -> Result<AdtoInstall?, AdtoError> {
    let id = await line.run { $0.core.device.deviceID(generation: generation) }
    let deviceID = await line.seams.within(Core.deviceIDWaitMs, id)
    if deviceID == nil {
      // Before the first try to register, the id of the install can still be only in
      // its own file, or have come with a backup of another phone. This settles it.
      let check = await line.run { $0.core.slots.install.registeredBefore() }
      _ = await check()
    }
    let installID = await line.run { $0.core.installID }
    guard let query = Self.query(deviceID: deviceID, installID: installID) else { return .success(nil) }
    let call = ApiCall(method: .get, path: "/api/v1/attribution?\(query)", origin: .sdk(generation: generation))
    let result: Result<AdtoInstall?, AdtoError>
    do throws(AdtoError) {
      result = .success(
        try await ApiClient(line).model(call, failure: "Failed to fetch attribution") { json in
          // Without it an answer about something else would be an organic install.
          json["matched"]?.bool == nil ? nil : AdtoInstall(json)
        })
    } catch {
      result = .failure(error)
    }
    return await line.run { [result] line in
      line.core.attributionAnswered(
        result, installID: installID, isAskedByInstall: deviceID == nil, generation: generation)
    }
  }

  private static func query(deviceID: String?, installID: String?) -> String? {
    if let deviceID { return "device_id=\(UrlText.queryComponent(deviceID))" }
    return installID.map { "install_id=\(UrlText.queryComponent($0))" }
  }
}

extension Core {
  /// - Parameter askedID: the id of the install when the server was asked. There can
  ///   be another one by now.
  fileprivate func attributionAnswered(
    _ result: Result<AdtoInstall?, AdtoError>, installID askedID: String?, isAskedByInstall: Bool, generation: Int
  ) -> Result<AdtoInstall?, AdtoError> {
    // The answer to a question from before a no is for nobody.
    guard canSend(generation) else { return .success(nil) }
    switch result {
    case .success(let install):
      // Not when there was one and it is gone: the server lost it, and this answer is
      // from before that.
      if askedID == nil, installID == nil, let id = install?.installId, !id.isEmpty { state.setInstallID(id) }
      return result
    case .failure(let error):
      guard error.statusCode == 404 else { return result }
      if isAskedByInstall, error.code == "install_not_found", let askedID { slots.install.recover(askedID) }
      return .success(nil)
    }
  }
}
