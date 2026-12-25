import Foundation
import XCTest

@testable import AdtoSDK

/// The order of `identify`, `logout`, events and answers about collection, also
/// when the app does not wait for its calls.
final class CustomerOrderTests: XCTestCase {
  private static let events = "/api/v1/events"

  // MARK: - Logout

  func testALogoutSendsWhatIsQueuedForTheCustomerAndForgetsThem() async {
    let h = Harness()
    await h.open()
    h.adto.identify(customerId: "c", signInMethod: .email)
    let logout = h.call { await $0.logout() }
    await h.settle()
    XCTAssertTrue(logout.isDone)
    XCTAssertEqual(fields(h.sentEvents, "customer_id", "sign_in_method"), ["c email"])
    h.adto.identify(customerId: "c", signInMethod: .email)
    await h.flush()
    XCTAssertEqual(fields(h.sentEvents, "customer_id", "sign_in_method"), ["c email", "c email"])
  }

  /// The app calls all of it in one go, and the answer to the logout's batch is
  /// late.
  func testALogoutDoesNotWaitAndDoesNotForgetTheNextCustomer() async {
    let h = Harness()
    await h.open()
    let answer = h.server.holdAnswers(to: Self.events)
    h.adto.identify(customerId: "A")
    await h.settle()
    h.jobs.pause()
    h.line.post { $0.core.logout(Answer()) }
    h.adto.trackEvent("nobody")
    h.adto.identify(customerId: "B")
    h.adto.trackEvent("of B")
    h.jobs.resume()
    await h.settle()
    XCTAssertEqual(h.saved("customer_id"), .string("B"))
    answer.release()
    await h.settle()
    XCTAssertEqual(h.saved("customer_id"), .string("B"))
    XCTAssertEqual(h.saved("last_identify"), .string(#"["B",null,null,null]"#))
    await h.flush()
    XCTAssertEqual(
      fields(h.sentEvents, "type", "customer_id"), ["identify A", "custom -", "identify B", "custom B"])
  }

  /// A process that ends while the logout still sends leaves no customer.
  func testTheCustomerIsForgottenBeforeTheAnswer() async {
    let h = Harness()
    await h.open()
    h.adto.identify(customerId: "A")
    _ = h.server.holdAnswers(to: Self.events)
    let logout = h.call { await $0.logout() }
    await h.settle()
    XCTAssertFalse(logout.isDone)
    XCTAssertNil(h.saved("customer_id"))
    XCTAssertNil(h.saved("last_identify"))
  }

  /// The logout can't be saved. The customer who comes after it can.
  func testACustomerAfterALogoutThatCouldNotBeSaved() async {
    let h = Harness()
    await h.open()
    h.adto.identify(customerId: "A")
    await h.settle()
    h.disk.failWrites(of: .sdkState)
    _ = h.call { await $0.logout() }
    await h.settle()
    XCTAssertEqual(h.disk[.logout], "{}")
    h.disk.failWrites(of: .sdkState, false)
    h.adto.identify(customerId: "B")
    await h.settle()
    await h.relaunch()
    await h.open()
    h.adto.trackEvent("a")
    await h.flush()
    XCTAssertEqual(h.sentEvents.last?["customer_id"], .string("B"))
  }

  // MARK: - Every logout and flush ends

  private enum Ending: CaseIterable { case logout, flush }

  private func start(_ ending: Ending, _ h: Harness) async -> Harness.Call<Void> {
    let call = h.call { adto in
      switch ending {
      case .logout: await adto.logout()
      case .flush: await adto.flush()
      }
    }
    await h.settle()
    return call
  }

  func testTheyEndAtOnceWhenThereIsNothingToWaitFor() async throws {
    for ending in Ending.allCases {
      for place in ["empty", "offline", "no", "unreadable", "before a yes", "before the screen"] {
        let h = Harness()
        if place == "offline" { h.server.reply(to: Self.events, .fails(.connection)) }
        if place == "unreadable" { h.disk.failReads(of: .sdkState) }
        await h.start(enabled: place != "before a yes")
        if place != "before the screen" { await h.sceneActive() }
        if place != "empty" { h.adto.trackEvent("a") }
        if place == "no" { try await h.adto.setEnabled(false) }
        let call = await start(ending, h)
        XCTAssertTrue(call.isDone, "\(ending), \(place)")
      }
    }
  }

  /// A batch that did not leave ends with the no. One that has left ends with its
  /// answer, or at the time limit of a request.
  func testTheyEndWhenANoComesInTheMiddle() async throws {
    for ending in Ending.allCases {
      for place in ["install", "device id", "connection", "answer"] {
        for saysYes in [false, true] {
          // The real install part, but where it would read the device id before the batch.
          let h = Harness(wiring: place == "device id" ? .standIns : .complete)
          if place == "install" { _ = h.server.holdAnswers(to: "/api/v1/app-installs") }
          await h.open()
          if place == "device id" { _ = h.device.hold(.deviceID) }
          if place == "connection" { _ = h.server.holdConnection(to: Self.events) }
          if place == "answer" { _ = h.server.holdAnswers(to: Self.events) }
          h.adto.trackEvent("a")
          let call = await start(ending, h)
          XCTAssertFalse(call.isDone, "\(ending), \(place)")
          try await h.adto.setEnabled(false)
          if saysYes { try await h.adto.setEnabled(true) }
          await h.settle()
          if place == "answer" {
            XCTAssertFalse(call.isDone)
            await h.advance(30_000)
          }
          XCTAssertTrue(call.isDone, "\(ending), \(place), then yes: \(saysYes)")
        }
      }
    }
  }

  // MARK: - A no and a yes around a batch

  /// Wherever a batch is when the no comes: after the yes only what is new arrives,
  /// the same `identify` as before with it.
  func testOnlyWhatIsNewArrivesAfterANoAndAYes() async throws {
    for place in ["install", "device id", "start", "connection", "answer"] {
      for answers in [[false, true], [false, true, true], [false, true, false, true]] {
        // The real install part, but where it would read the device id before the batch.
        let h = Harness(wiring: place == "device id" ? .standIns : .complete)
        var holds: [Hold] = []
        if place == "install" { holds.append(h.server.holdAnswers(to: "/api/v1/app-installs")) }
        await h.start()
        await h.sceneActive()
        if place == "device id" { holds.append(h.device.hold(.deviceID)) }
        if place == "start" { holds.append(h.server.holdStart(of: Self.events)) }
        if place == "connection" { holds.append(h.server.holdConnection(to: Self.events)) }
        if place == "answer" { holds.append(h.server.holdAnswers(to: Self.events)) }
        h.adto.identify(customerId: "c")
        h.adto.trackScreenView("old")
        await h.flush()
        let left = h.sentEvents.count
        XCTAssertEqual(left, place == "answer" ? 2 : 0)

        // Nothing of it waits for the one before.
        h.jobs.pause()
        for answer in answers {
          h.line.post { _ = $0.core.setEnabled(answer) }
          h.adto.trackEvent(answer ? "after a yes" : "after a no")
        }
        h.adto.trackScreenView("new")
        h.adto.identify(customerId: "c")
        h.jobs.resume()
        await h.settle()
        for hold in holds { hold.release() }
        await h.advance(60_000)

        let sent = h.sentEvents.dropFirst(left)
        let name = "\(place), \(answers)"
        // What a later no deleted is not there either.
        let yeses = answers.reversed().prefix { $0 }.count
        XCTAssertEqual(
          fields(Array(sent), "type", "event_name", "customer_id"),
          Array(repeating: "custom after a yes -", count: yeses) + ["screen_view new -", "identify - c"], name)
        XCTAssertNil(sent.dropFirst(yeses).first?["metadata"], name)
        XCTAssertEqual(h.disk.events, [], name)
      }
    }
  }

  // MARK: - Any order

  /// All orders of these calls in one go. In each, an event has the customer of the
  /// last `identify` before it, unless a logout or a no was in between, and nothing
  /// from before a no arrives.
  func testEveryOrderOfTheCalls() async {
    enum Call: CaseIterable { case identifyA, identifyB, logout, no, yes, event }
    func orders(_ calls: [Call]) -> [[Call]] {
      guard let first = calls.first else { return [[]] }
      return orders(Array(calls.dropFirst())).flatMap { rest in
        (0...rest.count).map { Array(rest[..<$0]) + [first] + Array(rest[$0...]) }
      }
    }
    for order in orders(Call.allCases) {
      let h = Harness()
      await h.open()
      h.jobs.pause()
      var (isOn, customer) = (true, String?.none)
      var expected: [String] = []
      for call in order + [.yes, .event] {
        switch call {
        case .identifyA, .identifyB:
          let id = call == .identifyA ? "A" : "B"
          h.adto.identify(customerId: id)
          if isOn {
            customer = id
            expected.append("identify \(id)")
          }
        case .logout:
          h.line.post { $0.core.logout(Answer()) }
          customer = nil
        case .no:
          h.line.post { _ = $0.core.setEnabled(false) }
          (isOn, customer, expected) = (false, nil, [])
        case .yes:
          h.line.post { _ = $0.core.setEnabled(true) }
          isOn = true
        case .event:
          h.adto.trackEvent("e")
          if isOn { expected.append("custom \(customer ?? "-")") }
        }
      }
      h.jobs.resume()
      await h.flush()
      // A second one for what came while the first was on its way.
      await h.flush()
      XCTAssertEqual(fields(h.sentEvents, "type", "customer_id"), expected, "\(order)")
      XCTAssertEqual(h.saved("customer_id")?.string, customer, "\(order)")
    }
  }
}
