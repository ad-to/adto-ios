import Foundation
import XCTest

@testable import AdtoSDK

/// Runs `Tests/BehaviourCases/behaviour-cases.json`, what every AdTo SDK must do,
/// against this one.
final class BehaviourCasesTests: XCTestCase {
  /// A part of the SDK that is not built yet.
  private enum Part { case install, links, events }

  /// The cases that can't pass yet, and what is missing. They run all the same:
  /// one that passes has to leave this list, and one that fails without being
  /// here is a mistake in the SDK.
  private static let waiting: [String: [Part]] = [
    "background-first-start": [.install, .events],
    "background-start-installed": [.install, .events],
    "background-start-then-closed": [.install, .events],
    "clock-learned": [.events],
    "clock-refused-batch": [.events],
    "clock-refused-link": [.links],
    "clock-small-gap": [.events],
    "consent-config-off-then-yes": [.install, .links, .events],
    "consent-no-choice": [.install],
    "consent-no-clears-and-lasts": [.events],
    "consent-no-during-backoff": [.install],
    "consent-no-during-registration": [.install],
    "consent-no-not-saved": [.events],
    "consent-no-then-yes": [.links, .events],
    "consent-no-while-batch-waits": [.install, .events],
    "consent-unreadable-logout": [.events],
    "consent-unreadable-yes": [.install, .events],
    "early-calls-same-turn": [.install, .events],
    "early-events": [.install, .events],
    "early-initial-link": [.install, .links],
    "early-link": [.install, .links],
    "early-slow-settings": [.install],
    "event-503-kept-400-dropped": [.events],
    "event-amount-not-a-number": [.events],
    "event-during-a-batch": [.events],
    "event-names-the-last-open": [.links, .events],
    "event-no-and-yes-during-a-batch": [.events],
    "event-resend": [.events],
    "event-seven-days": [.events],
    "event-twenty-at-once": [.events],
    "event-waits-for-the-install": [.install, .events],
    "identify-before-consent": [.events],
    "identify-gender": [.events],
    "identify-logout": [.events],
    "identify-logout-not-awaited": [.events],
    "identify-repeat": [.events],
    "identify-unknown-method": [.events],
    "install-13-days-tried-again": [.install],
    "install-400-next-launch": [.install],
    "install-app-closed": [.install],
    "install-given-up-after-14-days": [.install],
    "install-lost-across-a-no": [.install, .events],
    "install-lost-by-server": [.install, .events],
    "install-offline-foreground": [.install],
    "install-offline-retry": [.install],
    "install-once": [.install],
    "install-refused-keeps-waiting": [.install],
    "install-retry-after": [.install],
    "link-delivered-in-order": [.links],
    "link-expires-after-60-seconds": [.links],
    "link-inside-the-app": [.links],
    "link-launch-delivered-twice": [.links],
    "link-newest-waits": [.links],
    "link-parked-before-consent": [.links],
    "link-read-by-the-app": [.links],
    "link-same-url-again": [.links],
    "link-slow-details": [.links],
    "link-waits-for-first-listener": [.links],
    "ping-not-taken": [.install],
    "ping-once-a-day": [.install],
    "ping-server-day": [.install],
  ]

  /// Cases of the list above that pass with the small stand-ins of `StandIns`:
  /// all that they need from consent, the state, the queue and the start is there.
  private static let passWithStandIns: Set<String> = [
    "clock-learned", "clock-refused-batch", "clock-small-gap", "consent-no-clears-and-lasts", "consent-no-not-saved",
    "consent-no-while-batch-waits", "consent-unreadable-logout", "early-calls-same-turn", "early-slow-settings",
    "event-503-kept-400-dropped", "event-during-a-batch", "event-no-and-yes-during-a-batch", "event-resend",
    "event-seven-days", "event-twenty-at-once", "event-waits-for-the-install", "identify-logout",
    "identify-logout-not-awaited", "install-lost-across-a-no",
    "clock-refused-link", "consent-no-then-yes", "early-initial-link", "early-link",
    "link-delivered-in-order", "link-expires-after-60-seconds", "link-inside-the-app", "link-launch-delivered-twice",
    "link-newest-waits", "link-parked-before-consent", "link-read-by-the-app", "link-same-url-again",
    "link-slow-details", "link-waits-for-first-listener",
  ]

  func testEveryCaseForThisPhone() async throws {
    let file = try BehaviourFile.read()
    let cases = file.cases.filter { $0.platforms.contains("ios") }
    let unknown = Set(Self.waiting.keys).union(Self.passWithStandIns).subtracting(cases.map(\.id))
    XCTAssertEqual(unknown, [], "there is no such case")
    for behaviourCase in cases {
      let id = behaviourCase.id
      let failure = try await failure(of: behaviourCase, in: file, .complete)
      if let missing = Self.waiting[id] {
        XCTAssertNotNil(failure, "\(id) passes: take it off the list. It was waiting for \(missing)")
      } else if let failure {
        XCTFail("\(id): \(failure)")
      }
      if Self.passWithStandIns.contains(id) {
        let failure = try await self.failure(of: behaviourCase, in: file, .standIns)
        XCTAssertNil(failure, "\(id) with stand-ins")
      }
    }
    print(
      "behaviour-cases.json: \(cases.count - Self.waiting.count) of \(file.cases.count) cases pass, "
        + "\(Self.waiting.count) wait for a part of the SDK, \(file.cases.count - cases.count) are for Android only")
  }

  private func failure(
    of behaviourCase: BehaviourFile.Case, in file: BehaviourFile, _ wiring: Wiring
  ) async throws -> BehaviourRun.Failure? {
    do {
      try await BehaviourRun(file, behaviourCase, wiring: wiring).run()
      return nil
    } catch let failure as BehaviourRun.Failure {
      return failure
    }
  }

  // MARK: - The runner itself

  /// The file with one case that has these steps.
  private func file(_ steps: String, more: String = "") throws -> BehaviourFile {
    var json = try BehaviourFile.read().json
    let start = #""id":"made-up","topic":"t","about":"a","source":["none"],"start":{"setup":"installed"}"#
    json["cases"] = Json("[{\(start),\"steps\":[\(steps)]\(more)}]")
    return try BehaviourFile(.object(json))
  }

  func testAWordThatTheRunnerDoesNotKnowIsAnError() throws {
    for (steps, more) in [
      (#"{"jump":{}}"#, ""), (#"{"launch":{"fast":true}}"#, ""), (#"{"expect":{"mood":"good"}}"#, ""),
      (#"{"expect":{"requests":[{"send":"POST /x","body":{"a":{"$like":1}}}]}}"#, ""),
      (#"{"launch":{}}"#, #","note":"x""#),
      (#"{"flush":{},"fails":true}"#, ""), (#"{"wait":"-1s"}"#, ""), (#"{"wait":"soon"}"#, ""),
      (#"{"jump":{}}"#, #","native_only":"x""#),
    ] {
      XCTAssertThrowsError(try file(steps, more: more), steps + more) {
        XCTAssertTrue($0 is BehaviourFormat.Problem)
      }
    }
    XCTAssertNoThrow(try file(#"{"launch":{}},{"wait":"1s"}"#))
  }

  func testEverySurpriseFailsTheCase() async throws {
    let track = #"{"launch":{}},{"track_event":{"name":"a"}},{"flush":{}}"#
    func events(_ name: String) -> String {
      #",{"expect":{"requests":[{"send":"POST /api/v1/events","body":{"events":[{"event_name":"\#(name)"}]}}]}}"#
    }
    for (steps, text) in [
      (track, "not expected"), (track + #",{"expect":{"requests":[]}}"#, "1 sent, expected 0"),
      (#"{"launch":{}}"# + events("a"), "0 sent, expected 1"), (track + events("b"), #"is "a", expected "b""#),
      (track + events("a"), nil),
      (
        #"{"listen":{"links":"l"}},{"launch":{"config":{"enabled":false}}},{"link":"https://demo.adto.app/spring"}"#,
        "delivered to"
      ),
      (#"{"launch":{}},{"set_enabled":true,"fails":true}"#, "did not fail"),
      (#"{"launch":{}},{"expect":{"files":{".adto_logout.json":{}}}}"#, "is not there"),
      (#"{"launch":{}},{"expect":{"files":{".adto_sdk_state.json":{"$absent":true}}}}"#, "is there"),
      (#"{"launch":{}},{"expect":{"files":{".adto_sdk_state.json":{"ping_day":{"$day":"1d"}}}}}"#, "not"),
      (
        #"{"launch":{}},{"wait":"1m"},{"expect":{"files":{".adto_install.json":{"tracked_at":{"$time":"-2d"}}}}}"#,
        "not"
      ),
    ] as [(String, String?)] {
      let file = try file(steps)
      let failure = try await failure(of: file.cases[0], in: file, .standIns)
      if let text {
        XCTAssertTrue(failure?.description.contains(text) ?? false, "\(steps): \(failure?.description ?? "passed")")
      } else {
        XCTAssertNil(failure)
      }
    }
  }
}
