import Foundation
import XCTest

@testable import AdtoSDK

/// What `identify` sends, and when a repeat sends nothing.
final class IdentifyTests: XCTestCase {
  private let h = Harness()

  private func relaunch(enabled: Bool = true) async {
    await h.relaunch()
    await h.open(enabled: enabled)
  }

  // MARK: - The event

  func testTheWholeEvent() async {
    await h.open()
    h.adto.identify(
      customerId: "c", name: "Ada", email: "ada@example.com", phone: "+100", gender: .female, signInMethod: .apple)
    await h.flush()
    var event = h.sentEvents.first ?? [:]
    for key in ["client_event_id", "client_timestamp", "session_id"] {
      XCTAssertNotNil(event[key]?.string)
      event[key] = nil
    }
    XCTAssertEqual(
      event,
      [
        "customer_id": .string("c"), "email": .string("ada@example.com"), "gender": .string("f"),
        "name": .string("Ada"), "phone": .string("+100"), "sign_in_method": .string("apple"),
        "type": .string("identify"),
      ])
  }

  func testTheGenderIsFOrMAndLeftOutWhenThereIsNone() async {
    await h.open()
    h.adto.identify(customerId: "1", gender: .female)
    h.adto.identify(customerId: "2", gender: .male)
    h.adto.identify(customerId: "3")
    await h.flush()
    XCTAssertEqual(fields(h.sentEvents, "customer_id", "gender"), ["1 f", "2 m", "3 -"])
  }

  func testEverySignInMethodByItsName() async {
    await h.open()
    for method in [AdtoSignInMethod.email, .google, .apple, .facebook, .github, .phone, .guest, .other] {
      h.adto.identify(customerId: "c", signInMethod: method)
    }
    h.adto.identify(customerId: "c")
    await h.flush()
    XCTAssertEqual(
      fields(h.sentEvents, "sign_in_method"),
      ["email", "google", "apple", "facebook", "github", "phone", "guest", "other", "-"])
  }

  // MARK: - A repeat

  func testARepeatSendsNothingAndAChangeOfAnyValueIsSent() async {
    await h.open()
    let calls: [@Sendable (Adto) -> Void] = [
      { $0.identify(customerId: "c") },
      { $0.identify(customerId: "c", name: "n") },
      { $0.identify(customerId: "c", email: "n") },
      { $0.identify(customerId: "c", phone: "n") },
      { $0.identify(customerId: "c", gender: .male) },
      { $0.identify(customerId: "c", gender: .female) },
      { $0.identify(customerId: "c", signInMethod: .google) },
      { $0.identify(customerId: "c", signInMethod: .apple) },
      { $0.identify(customerId: "c", gender: .female, signInMethod: .apple) },
      { $0.identify(customerId: "d") },
      { $0.identify(customerId: "c") },
    ]
    for (index, identify) in calls.enumerated() {
      identify(h.adto)
      identify(h.adto)
      await h.settle()
      XCTAssertEqual(h.disk.events.count, index + 1)
    }
    await h.flush()
    XCTAssertEqual(h.sentIdentifies.count, calls.count)
  }

  /// The text is compared with one that another AdTo SDK can have saved.
  func testTheSavedTextIsThatOfTheOtherSDKs() async {
    await h.open()
    for (user, text) in [
      (AdtoUser(customerId: "c"), #"["c",null,null,null]"#),
      (AdtoUser(customerId: "c", name: "Ada"), #"["c","Ada",null,null]"#),
      (AdtoUser(customerId: "c", name: "Ada", gender: .female), #"["c","Ada",null,null,"f"]"#),
      (AdtoUser(customerId: "c", signInMethod: .google), #"["c",null,null,null,null,"google"]"#),
      (AdtoUser(customerId: "c", gender: .male, signInMethod: .guest), #"["c",null,null,null,"m","guest"]"#),
      (
        AdtoUser(customerId: "a/b", name: "Zoë \"Z\"\n\u{1}", email: "z@example.com", phone: "+1"),
        #"["a/b","Zoë \"Z\"\n\u0001","z@example.com","+1"]"#
      ),
    ] {
      await h.core { $0.identify(user) }
      XCTAssertEqual(h.saved("last_identify"), .string(text))
    }
  }

  func testARepeatIsKnownAtTheNextLaunchAndForgottenAtALogout() async {
    await h.open()
    h.adto.identify(customerId: "c", gender: .female)
    await h.flush()
    XCTAssertEqual(h.sentIdentifies.count, 1)

    await relaunch()
    h.adto.identify(customerId: "c", gender: .female)
    await h.flush()
    XCTAssertEqual(h.sentIdentifies.count, 0)

    _ = h.call { await $0.logout() }
    await h.settle()
    h.adto.identify(customerId: "c", gender: .female)
    await h.flush()
    XCTAssertEqual(fields(h.sentIdentifies, "gender"), ["f"])
  }

  func testWhatAnEarlierVersionSavedIsStillTheLastOne() async {
    h.disk[.sdkState] = #"{"customer_id":"c","last_identify":"[\"c\",\"Ada\",null,null,\"f\"]"}"#
    await h.open()
    h.adto.identify(customerId: "c", name: "Ada", gender: .female)
    await h.flush()
    XCTAssertEqual(h.sentIdentifies.count, 0)
    h.adto.identify(customerId: "c", name: "Ada", gender: .female, signInMethod: .apple)
    await h.flush()
    XCTAssertEqual(fields(h.sentIdentifies, "sign_in_method"), ["apple"])
  }

  func testOneThatCouldNotBeSentGoesOutOnceAtTheNextLaunch() async {
    h.server.reply(to: "/api/v1/events", .error(503, "unavailable"), .json("{}"))
    await h.open()
    h.adto.identify(customerId: "c", signInMethod: .phone)
    await h.flush()
    let refused = h.sentIdentifies
    XCTAssertEqual(refused.count, 1)

    await relaunch()
    h.adto.identify(customerId: "c", signInMethod: .phone)
    await h.flush()
    XCTAssertEqual(h.sentIdentifies, refused)
  }

  /// Wherever the process ends, no saved event has the customer before, and the
  /// next call sends what was lost.
  func testAProcessThatEndsInTheMiddle() async {
    for changes in 0...4 {
      let files = CutDisk()
      let h = Harness(files: files)
      await h.open()
      h.adto.identify(customerId: "old")
      await h.flush()
      files.keep(changes)
      h.adto.identify(customerId: "new", name: "Ada")
      h.adto.trackEvent("a")
      await h.settle()

      await h.relaunch()
      files.keep(nil)
      await h.start()
      let isQueued = !files.disk.events.isEmpty
      h.adto.trackEvent("b")
      h.adto.identify(customerId: "new", name: "Ada")
      h.adto.trackEvent("c")
      await h.sceneActive()
      XCTAssertGreaterThan(h.sentIdentifies.count, 0, "after \(changes) changes")
      XCTAssertEqual(h.sentEvents.last?["customer_id"], .string("new"))
      if isQueued {
        XCTAssertFalse(fields(h.sentEvents, "customer_id").contains("old"), "after \(changes) changes")
      }
    }
  }

  // MARK: - Before the first yes

  /// Calls `identify` for each, then says yes.
  private func sentAfterAYes(_ users: [AdtoUser], relaunchAfter: Int? = nil) async throws -> [JsonObject] {
    await h.open(enabled: false)
    for (index, user) in users.enumerated() {
      await h.core { $0.identify(user) }
      if index + 1 == relaunchAfter { await relaunch(enabled: false) }
    }
    h.adto.trackEvent("cart")
    await h.settle()
    XCTAssertEqual(h.sentEvents, [])
    XCTAssertNil(h.saved("last_identify"), "it may never be sent")
    try await h.adto.setEnabled(true)
    await h.settle()
    return h.sentEvents
  }

  func testARepeatBeforeTheFirstYesWaitsOnce() async throws {
    let user = AdtoUser(customerId: "c", name: "Ada")
    let sent = try await sentAfterAYes([user, user, user])
    XCTAssertEqual(fields(sent, "type", "customer_id"), ["identify c", "custom c"])
  }

  func testARepeatIsComparedWithTheSavedEvents() async throws {
    let users = [AdtoGender.female, .female, .male].map { AdtoUser(customerId: "c", gender: $0) }
    let sent = try await sentAfterAYes(users, relaunchAfter: 1)
    XCTAssertEqual(fields(sent, "type", "gender"), ["identify f", "identify m", "custom -"])
  }

  func testAChangeAndAChangeBackAreKept() async throws {
    var users = ["A", "B", "A", "A"].map { AdtoUser(customerId: $0) }
    users += [(AdtoGender.female, nil), (.female, .google), (.male, .google), (.male, .apple), (.male, .google)].map {
      AdtoUser(customerId: "A", gender: $0, signInMethod: $1)
    }
    users += [AdtoUser(customerId: "A", gender: .male), AdtoUser(customerId: "A", gender: .male)]
    let sent = try await sentAfterAYes(users)
    XCTAssertEqual(
      fields(sent, "customer_id", "gender", "sign_in_method"),
      [
        "A - -", "B - -", "A - -", "A f -", "A f google", "A m google", "A m apple", "A m google", "A m -",
        "A - -",
      ])
  }

  func testARepeatAfterALogoutIsKept() async throws {
    await h.open(enabled: false)
    h.adto.identify(customerId: "c")
    _ = h.call { await $0.logout() }
    await h.settle()
    h.adto.identify(customerId: "c")
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.sentIdentifies.count, 2)
  }

  /// The server takes no event that is older than a week. The customer of an app
  /// that asks so late must still get there.
  func testOneThatGotTooOldBeforeTheYesIsSentAgain() async throws {
    await h.open(enabled: false)
    h.adto.identify(customerId: "c")
    await h.advance(8 * 86_400_000)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.sentIdentifies.count, 0)
    h.adto.identify(customerId: "c")
    await h.flush()
    XCTAssertEqual(h.sentIdentifies.count, 1)
  }

  /// It is still in the queue then, and leaves it unsent.
  func testOneThatGotTooOldBeforeTheScreenIsSentAgain() async throws {
    await h.start(enabled: false)
    h.adto.identify(customerId: "c")
    await h.advance(8 * 86_400_000)
    try await h.adto.setEnabled(true)
    h.adto.identify(customerId: "c")
    await h.settle()
    XCTAssertEqual(h.disk.events.count, 2)
    await h.sceneActive()
    XCTAssertEqual(h.sentIdentifies.count, 1)
  }

  // MARK: - A no

  func testANoDropsOneThatWaits() async throws {
    await h.open(enabled: false)
    h.adto.identify(customerId: "c", gender: .female)
    await h.settle()
    XCTAssertEqual(h.disk.events.count, 1)
    try await h.adto.setEnabled(false)
    h.adto.identify(customerId: "c", gender: .male)
    await h.settle()
    XCTAssertEqual(h.disk.events, [])
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.sentEvents, [])
    XCTAssertNil(h.saved("customer_id"))
  }

  /// The queue could not take the first one, so the same values are no repeat.
  func testOneThatTheQueueCouldNotTakeIsSentAtTheNextLaunch() async {
    h.disk[.eventQueue] = ""
    h.disk.failReads(of: .eventQueue)
    await h.open()
    h.adto.identify(customerId: "c", name: "Ada")
    await h.flush()
    XCTAssertEqual(h.sentEvents.count, 0)

    h.disk.failReads(of: .eventQueue, false)
    await relaunch()
    h.adto.identify(customerId: "c", name: "Ada")
    h.adto.identify(customerId: "c", name: "Ada")
    await h.flush()
    XCTAssertEqual(fields(h.sentEvents, "customer_id"), ["c"])
  }

  /// It never leaves the phone, so no later call with these values may count as its
  /// repeat. The events after it still name the customer.
  func testOneThatIsTooLargeIsNotRemembered() async {
    await h.open()
    h.adto.identify(customerId: "c", name: String(repeating: "x", count: EventQueue.maxEventBytes))
    await h.settle()
    XCTAssertEqual(h.disk.events, [])
    XCTAssertNil(h.saved("last_identify"))
    h.adto.trackEvent("a")
    await h.flush()
    XCTAssertEqual(fields(h.sentEvents, "type", "customer_id"), ["custom c"])
  }

  func testARepeatAfterANoAndAYesIsSent() async throws {
    await h.open()
    h.adto.identify(customerId: "c", gender: .female)
    await h.flush()
    try await h.adto.setEnabled(false)
    h.adto.identify(customerId: "c", gender: .female)
    await h.settle()
    XCTAssertNil(h.saved("last_identify"))
    XCTAssertNil(h.saved("customer_id"))

    await relaunch()
    h.adto.identify(customerId: "c", gender: .female)
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.sentEvents, [])
    h.adto.identify(customerId: "c", gender: .female)
    await h.flush()
    XCTAssertEqual(fields(h.sentEvents, "customer_id", "gender"), ["c f"])
  }

  func testNothingIsKeptWhileTheChoiceIsUnknown() async throws {
    h.disk[.sdkState] = ""
    await h.open()
    h.adto.identify(customerId: "c", gender: .female)
    h.adto.trackEvent("a")
    await h.settle()
    XCTAssertEqual(h.disk[.sdkState], "")
    XCTAssertEqual(h.disk.events, [])
    try await h.adto.setEnabled(true)
    await h.settle()
    XCTAssertEqual(h.sentEvents, [])
  }
}
