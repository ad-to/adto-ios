/// The customer and what they do in the app: makes the events and gives them to the
/// queue. `Core` drops every call under a no before it comes here.
final class Telemetry: TelemetrySlot {
  private unowned let core: Core
  /// The screen that the next one comes after.
  private var lastScreen: String?

  init(_ core: Core) {
    self.core = core
  }

  // MARK: - The customer

  /// An app can call this at every launch: the same values as the last time send
  /// nothing.
  func identify(_ user: AdtoUser) {
    let key = Self.key(of: user)
    guard key != core.state.lastIdentify else { return }
    // Before the first yes an event can get too old and never be sent. So a repeat is
    // left out only while the one before is still in the queue.
    let mayBeQueued = !core.isEnabled && core.state.customerID == user.customerId
    core.state.setCustomer(user.customerId)
    core.record(
      [
        "type": .string("identify"),
        "customer_id": .string(user.customerId),
        "name": Json(user.name),
        "email": Json(user.email),
        "phone": Json(user.phone),
        "gender": Json(user.gender?.wire),
        "sign_in_method": Json(user.signInMethod?.wire),
      ], unlessRepeated: mayBeQueued)
    // Saved after the event. A process that ends in between sends it twice, the
    // other way round it would never send it. Nor is it saved for an event that the
    // queue could not take.
    if core.isEnabled, core.queue.isKeeping { core.state.setCustomer(user.customerId, identifyKey: key) }
  }

  /// The same text as in the other AdTo SDKs, because the saved one can be theirs.
  /// What an app without a gender or a sign-in method gets is the text of the
  /// versions that did not know them.
  private static func key(of user: AdtoUser) -> String {
    var values = [user.customerId, user.name, user.email, user.phone]
    // With a method the gender keeps its place, so neither reads as the other.
    if user.gender != nil || user.signInMethod != nil { values.append(user.gender?.wire) }
    if let method = user.signInMethod { values.append(method.wire) }
    return Json.array(values.map { Json($0) ?? .null }).text
  }

  /// The next customer did not come from this one's last screen.
  func logout(_ done: Answer<Void>) {
    lastScreen = nil
    core.flush(done)
  }

  // MARK: - Events

  func trackEvent(_ name: String, data: [String: AdtoValue]) {
    record(["type": .string("custom"), "event_name": .string(name)], data)
  }

  func trackConversion(_ conversion: AdtoConversion) {
    // Such as a price that could not be read. No amount is right for it, not even 0.
    guard conversion.revenue.isFinite else {
      return core.seams.log.debug("A conversion was dropped: its revenue is not a number")
    }
    record(
      [
        "type": .string("conversion"),
        "event_name": .string(conversion.eventName ?? conversion.transactionType.wire),
        "revenue": .double(conversion.revenue),
        "currency": Json(conversion.currency),
        "product_id": Json(conversion.productId),
        "transaction_id": Json(conversion.transactionId),
        "original_transaction_id": Json(conversion.originalTransactionId),
        "store": Json(conversion.store?.wire),
        "purchase_type": Json(conversion.purchaseType?.wire),
        "quantity": Json(conversion.quantity.map(Int64.init)),
        "app_store_jws": Json(conversion.appStoreJWS),
        "transaction_type": .string(conversion.transactionType.wire),
      ], conversion.metadata)
  }

  func trackScreenView(_ name: String, params: [String: AdtoValue]) {
    guard let screen = ScreenParams.name(name) else {
      return core.seams.log.debug("A screen view was dropped: its name is empty")
    }
    let metadata: JsonObject = [
      "previous_screen": Json(lastScreen), "params": ScreenParams.json(params).map(Json.object),
    ]
    lastScreen = screen
    core.record([
      "type": .string("screen_view"), "event_name": .string(screen),
      "metadata": metadata.pairs.isEmpty ? nil : .object(metadata),
    ])
  }

  private func record(_ event: JsonObject, _ data: [String: AdtoValue]) {
    guard let metadata = EventMetadata.json(data) else {
      return core.seams.log.debug("An event was dropped: its data is larger than 32 KB")
    }
    var event = event
    if !data.isEmpty { event["metadata"] = .object(metadata) }
    core.record(event)
  }

  func sendBatch(_ events: [JsonObject], generation: Int) -> Job<BatchOutcome> {
    core.sendEvents(events, generation: generation)
  }

  // MARK: - Consent

  /// The screens before a no are not told after it.
  func collectionOff() {
    lastScreen = nil
  }
}
