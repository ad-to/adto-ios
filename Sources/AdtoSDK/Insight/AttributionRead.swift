/// Asks the server what it knows about this install. Beside the line.
struct AttributionRead: Sendable {
  let line: AdtoLine
  let generation: Int

  /// - Returns: nil when the server knows no install, when there is nothing to ask
  ///   it by, and after a no.
  func run() async -> Result<AdtoInstall?, AdtoError> {
    let id = await line.run { $0.core.device.deviceID(generation: generation) }
    let deviceID = await line.seams.within(Core.deviceIDWaitMs, id)
    var isOwn = false
    if deviceID == nil {
      // Before the first try to register, the id of the install can still be only in
      // its own file, or have come with a backup of another phone.
      let check = await line.run { $0.core.slots.install.registeredBefore() }
      isOwn = await check()
    }
    // An id that nobody compared with this phone yet is not asked for.
    let installID = await line.run { [isOwn] line in
      isOwn || line.core.registrar?.isChecked == true ? line.core.installID : nil
    }
    guard let query = Self.query(deviceID: deviceID, installID: installID) else { return .success(nil) }
    let call = ApiCall(method: .get, path: "/api/v1/attribution?\(query)", origin: .sdk(generation: generation))
    let result: Result<HttpResponse?, TransportException>
    do throws(TransportException) {
      result = .success(try await ApiClient(line).send(call))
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
    _ result: Result<HttpResponse?, TransportException>, installID askedID: String?, isAskedByInstall: Bool,
    generation: Int
  ) -> Result<AdtoInstall?, AdtoError> {
    let failure = "Failed to fetch attribution"
    // The answer to a question from before a no is for nobody.
    guard canSend(generation) else { return .success(nil) }
    let response: HttpResponse
    switch result {
    case .success(let answer?): response = answer
    case .success(nil): return .success(nil)
    case .failure(let error): return .failure(.noAnswer(error, failure: failure))
    }
    // Something in between, such as a gateway whose server is down or the sign-in page
    // of a Wi-Fi network, knows nothing about the install.
    if [200, 404].contains(response.status), response.headers["x-request-id"] == nil {
      return .failure(.unreadable(response, failure: failure))
    }
    let json = Json(response.body)?.object
    switch response.status {
    case 200:
      // Without `matched` an answer about something else would be an organic install.
      guard let json, json["matched"]?.bool != nil else { return .failure(.unreadable(response, failure: failure)) }
      let install = AdtoInstall(json)
      // Only when the registration is over and left none. Before that the answer can be
      // about an earlier install of this phone, or one that the server has lost since,
      // and events would name it.
      if registrar?.isSettled == true, registrar?.isChecked == true, installID == nil, let id = install.installId,
        !id.isEmpty
      {
        state.setInstallID(id)
      }
      return .success(install)
    case 404:
      if isAskedByInstall, json?["error"]?.object?["code"]?.string == "install_not_found", let askedID {
        slots.install.recover(askedID)
      }
      return .success(nil)
    default:
      return .failure(.refused(response, failure: failure, nowMs: serverClock.nowMs))
    }
  }
}
