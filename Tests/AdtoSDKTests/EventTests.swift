import Foundation
import XCTest

@testable import AdtoSDK

/// What the calls for events put into the queue.
final class EventTests: XCTestCase {
  private let h = Harness()

  /// Without what every event has, which other tests check.
  private func own(_ event: JsonObject?) -> JsonObject {
    var event = event ?? [:]
    for key in ["client_event_id", "client_timestamp", "session_id"] { event[key] = nil }
    return event
  }

  // MARK: - The events

  func testARefundIsAConversionWithItsTransaction() async {
    await h.open()
    h.adto.trackConversion(
      revenue: 4.99, currency: "EUR", productId: "pro_monthly", transactionId: "2", originalTransactionId: "1",
      store: .appStore, purchaseType: .subscription, transactionType: .refund)
    await h.flush()
    XCTAssertEqual(
      own(h.sentEvents.first),
      [
        "currency": .string("EUR"), "event_name": .string("refund"), "original_transaction_id": .string("1"),
        "product_id": .string("pro_monthly"), "purchase_type": .string("subscription"), "revenue": .double(4.99),
        "store": .string("app_store"), "transaction_id": .string("2"), "transaction_type": .string("refund"),
        "type": .string("conversion"),
      ])
  }

  func testTheOtherValuesOfAConversion() async {
    await h.open()
    h.adto.trackConversion(
      revenue: 0.5, eventName: "renewal", store: .play, purchaseType: .oneTime, quantity: 3,
      appStoreJWS: "header.payload.signature", metadata: ["screen": "paywall"])
    await h.flush()
    XCTAssertEqual(
      own(h.sentEvents.first),
      [
        "app_store_jws": .string("header.payload.signature"), "event_name": .string("renewal"),
        "metadata": .object(["screen": .string("paywall")]), "purchase_type": .string("one_time"),
        "quantity": .int(3), "revenue": .double(0.5), "store": .string("play"),
        "transaction_type": .string("purchase"), "type": .string("conversion"),
      ])
  }

  func testAConversionWithoutANameIsNamedAfterItsKind() async {
    await h.open()
    for type in [AdtoTransactionType.purchase, .refund, .cancel] {
      h.adto.trackConversion(revenue: 1, transactionType: type)
    }
    await h.settle()
    XCTAssertEqual(fields(h.disk.events, "event_name"), ["purchase", "refund", "cancel"])
  }

  func testACustomEventWithAndWithoutData() async {
    await h.open()
    h.adto.trackEvent("a")
    h.adto.trackEvent("b", data: ["plan": "pro"])
    await h.flush()
    XCTAssertEqual(own(h.sentEvents.first), ["event_name": .string("a"), "type": .string("custom")])
    XCTAssertEqual(h.sentEvents.last?["metadata"], .object(["plan": .string("pro")]))
  }

  // MARK: - Values

  func testARevenueThatIsNoNumberRecordsNothing() async {
    var config = Harness.config
    config.debugLogging = true
    await h.start(config)
    for revenue in [Double.nan, .infinity, -.infinity] { h.adto.trackConversion(revenue: revenue) }
    h.adto.trackConversion(revenue: 0)
    await h.settle()
    XCTAssertEqual(fields(h.disk.events, "revenue").count, 1)
    XCTAssertEqual(h.log.debugLines.count, 3)
  }

  func testADateIsSentAsItsUTCTimeAndWhatJSONLacksIsLeftOut() async {
    await h.open()
    let data: [String: AdtoValue] = ["at": .date(IsoTime.date(ms: 1_797_325_200_000)), "bad": .double(.nan)]
    h.adto.trackEvent("booked", data: data)
    h.adto.trackConversion(revenue: 9.99, metadata: data)
    await h.flush()
    let metadata = Json.object(["at": .string("2026-12-15T09:00:00.000Z")])
    XCTAssertEqual(h.sentEvents.map { $0["metadata"] }, [metadata, metadata])
  }

  /// The debug line says why, and nothing of what the app gave.
  func testDataThatIsTooLargeLosesItsOwnEventOnly() async {
    var config = Harness.config
    config.debugLogging = true
    await h.start(config)
    h.adto.trackEvent("secret-1", data: ["secret": .string(String(repeating: "x", count: 40_000))])
    h.adto.trackConversion(revenue: 1, eventName: "secret-2", metadata: ["secret": .array(Self.endless)])
    h.adto.trackScreenView("  ", params: ["secret": 1])
    h.adto.trackEvent("fine")
    await h.settle()
    XCTAssertEqual(fields(h.disk.events, "event_name"), ["fine"])
    XCTAssertEqual(h.log.debugLines.count, 3)
    XCTAssertFalse(h.log.debugLines.joined().contains("secret"))
  }

  /// Small in memory, because all of its lists are the same one, and as text longer
  /// than any phone can hold.
  static let endless: [AdtoValue] = (0..<30).reduce([1]) { list, _ in [.array(list), .array(list), .array(list)] }

  func testAChangeAfterTheCallDoesNotCount() async {
    await h.open()
    var data: [String: AdtoValue] = ["a": [1]]
    h.jobs.pause()
    h.adto.trackEvent("e", data: data)
    data["a"] = [2]
    data["b"] = 3
    h.jobs.resume()
    await h.settle()
    XCTAssertEqual(h.disk.events.first?["metadata"], .object(["a": .array([.int(1)])]))
  }

  // MARK: - Screens

  func testAScreenNamesTheOneBefore() async {
    await h.open()
    h.adto.trackScreenView("home")
    h.adto.trackScreenView("  ")
    h.adto.trackScreenView(
      "\n product ",
      params: [
        "id": 42, "promo": true, "label": .string(String(repeating: "x", count: 300)), "nested": ["a": 1],
        "missing": nil, "ratio": .double(.nan),
      ])
    h.adto.trackScreenView("product")
    await h.flush()
    XCTAssertEqual(
      fields(h.sentEvents, "type", "event_name"), ["home", "product", "product"].map { "screen_view \($0)" })
    XCTAssertEqual(
      h.sentEvents.map { $0["metadata"] },
      [
        nil,
        .object([
          "params": .object([
            "id": .int(42), "label": .string(String(repeating: "x", count: 256)), "promo": .bool(true),
          ]),
          "previous_screen": .string("home"),
        ]),
        .object(["previous_screen": .string("product")]),
      ])
  }

  func testALogoutForgetsTheLastScreen() async {
    await h.open()
    h.adto.identify(customerId: "A")
    h.adto.trackScreenView("inbox of A")
    _ = h.call { await $0.logout() }
    await h.settle()
    h.adto.identify(customerId: "B")
    h.adto.trackScreenView("home")
    await h.flush()
    let last = h.sentEvents.last
    XCTAssertEqual(last?["event_name"], .string("home"))
    XCTAssertEqual(last?["customer_id"], .string("B"))
    XCTAssertNil(last?["metadata"])
  }

  func testANoForgetsTheLastScreen() async throws {
    await h.open()
    h.adto.trackScreenView("before")
    try await h.adto.setEnabled(false)
    h.adto.trackScreenView("under a no")
    try await h.adto.setEnabled(true)
    h.adto.trackScreenView("after")
    h.adto.trackScreenView("last")
    await h.flush()
    XCTAssertEqual(fields(h.sentEvents, "event_name"), ["after", "last"])
    XCTAssertEqual(
      h.sentEvents.map { $0["metadata"] }, [nil, .object(["previous_screen": .string("after")])])
  }

  // MARK: - When

  /// The settings are awaited for up to 2.5 seconds after the first screen.
  func testWhatComesBeforeTheScreenOrTheSettingsWaits() async {
    let settings = h.server.holdAnswers(to: "/api/v1/sdk-config")
    await h.start()
    h.adto.identify(customerId: "c")
    h.adto.trackEvent("before the screen")
    await h.sceneActive()
    h.adto.trackConversion(revenue: 1)
    h.adto.trackScreenView("home")
    await h.flush()
    XCTAssertEqual(h.sentEvents, [])
    XCTAssertEqual(h.disk.events.count, 4)
    settings.release()
    await h.settle()
    XCTAssertEqual(fields(h.sentEvents, "type"), ["identify", "custom", "conversion", "screen_view"])
    XCTAssertEqual(Set(fields(h.sentEvents, "customer_id")), ["c"])
  }

  func testNothingIsKeptUnderANo() async throws {
    await h.open()
    try await h.adto.setEnabled(false)
    h.adto.trackEvent("a")
    h.adto.trackConversion(revenue: 1)
    h.adto.trackScreenView("s")
    await h.settle()
    XCTAssertEqual(h.disk.events, [])
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.sentEvents, [])
  }

  private static func open(_ slug: String) -> LastOpen {
    LastOpen(slug: slug, clickID: nil, openedAtMs: 1_798_100_000_000, clockGapMs: nil)
  }

  /// The customer, the last link and the session are those of the call, however late
  /// the event is sent.
  func testAnEventBelongsToTheMomentOfTheCall() async {
    h.server.reply(to: "/api/v1/events", .fails(.connection), .json("{}"))
    await h.open()
    h.adto.identify(customerId: "A")
    await h.core { $0.state.setLastOpen(Self.open("spring")) }
    h.adto.trackEvent("a")
    h.adto.identify(customerId: "B")
    await h.core { $0.state.setLastOpen(Self.open("summer")) }
    h.adto.trackEvent("b")
    await h.flush()
    let session = await h.core { $0.sessionID }

    await h.relaunch()
    await h.start()
    _ = h.call { await $0.logout() }
    await h.settle()
    await h.core { $0.state.setLastOpen(nil) }
    h.adto.trackEvent("c")
    await h.sceneActive()
    XCTAssertEqual(
      fields(h.sentEvents.filter { $0["type"] == .string("custom") }, "event_name", "customer_id", "open_slug"),
      ["a A spring", "b B summer", "c - -"])
    let sessions = h.sentEvents.map { $0["session_id"]?.string }
    XCTAssertEqual(sessions.dropLast(), [session, session, session, session])
    XCTAssertNotEqual(sessions.last, session)
  }
}
