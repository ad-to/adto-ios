import Foundation
import XCTest

@testable import AdtoSDK

/// Runs `Tests/BehaviourCases/behaviour-cases.json`, what every AdTo SDK must do,
/// against this one.
final class BehaviourCasesTests: XCTestCase {
  /// The cases that can't pass yet, and which part of the SDK is missing for each. They
  /// run all the same: one that passes has to leave this list, and one that fails without
  /// being here is a mistake in the SDK.
  private static let waiting: [String: String] = [
    "consent-yes-waits-for-settings": "links that are reported after a first yes without waiting for the settings"
  ]

  func testEveryCaseForThisPhone() async throws {
    let file = try BehaviourFile.read()
    let cases = file.cases.filter { $0.platforms.contains("ios") }
    let unknown = Set(Self.waiting.keys).subtracting(cases.map(\.id))
    XCTAssertEqual(unknown, [], "there is no such case")
    for behaviourCase in cases {
      let id = behaviourCase.id
      let failure = try await failure(of: behaviourCase, in: file, .complete)
      if let missing = Self.waiting[id] {
        XCTAssertNotNil(failure, "\(id) passes: take it off the list. It was waiting for \(missing)")
      } else if let failure {
        XCTFail("\(id): \(failure)")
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
  private func file(_ steps: String, more: String = "", start startMore: String = "") throws -> BehaviourFile {
    var json = try BehaviourFile.read().json
    let start = #""id":"made-up","topic":"t","about":"a","source":["none"],"start":{"setup":"installed"\#(startMore)}"#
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
    for infoPlist in [#"{"CFBundleName":"x"}"#, #"{"AttributionCopyEndpoint":""}"#, "true"] {
      XCTAssertThrowsError(try file(#"{"launch":{}}"#, start: #","info_plist":\#(infoPlist)"#), infoPlist)
    }
    XCTAssertNoThrow(try file(#"{"launch":{}}"#, start: #","info_plist":{"AttributionCopyEndpoint":"x"}"#))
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
