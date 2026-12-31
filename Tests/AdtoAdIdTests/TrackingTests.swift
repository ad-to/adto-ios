import AdtoSDK
import Foundation
import XCTest

@testable import AdtoAdId

/// When the phone gives the advertising id, and when the user is asked.
final class TrackingTests: XCTestCase {
  private static let id = "6D92078A-8246-4BA4-AE5B-76104861E7DC"

  // MARK: - The id

  func testAnAllowedIDIsGivenAsItIs() {
    let id = Tracking(phone: FakePhone(.authorized, id: Self.id)).advertisingID()
    XCTAssertEqual(id.id, Self.id)
    XCTAssertFalse(id.limited)
  }

  func testWithoutThePermissionTheIDIsNotEvenRead() {
    for status: AdtoTrackingStatus in [.notDetermined, .restricted, .denied, .notSupported] {
      let phone = FakePhone(status, id: Self.id)
      let id = Tracking(phone: phone).advertisingID()
      XCTAssertNil(id.id, "\(status)")
      XCTAssertTrue(id.limited, "\(status)")
      XCTAssertEqual(phone.entries, [], "\(status)")
    }
  }

  func testAnIDOfZerosIsNone() {
    for zeros in ["00000000-0000-0000-0000-000000000000", ""] {
      let id = Tracking(phone: FakePhone(.authorized, id: zeros)).advertisingID()
      XCTAssertNil(id.id)
      XCTAssertTrue(id.limited)
    }
  }

  // MARK: - The question

  func testTheQuestionIsAskedOnceTheAppIsActive() async {
    for answer: AdtoTrackingStatus in [.authorized, .denied] {
      let phone = FakePhone(.notDetermined, answer: answer)
      let status = await Tracking(phone: phone).request()
      XCTAssertEqual(status, answer)
      XCTAssertEqual(phone.entries, ["active", "ask"])
    }
  }

  func testAUserWhoHasAnsweredIsNotAskedAgain() async {
    for known: AdtoTrackingStatus in [.authorized, .denied, .restricted, .notSupported] {
      let phone = FakePhone(known)
      let status = await Tracking(phone: phone).request()
      XCTAssertEqual(status, known)
      XCTAssertEqual(phone.entries, [])
    }
  }

  /// iOS would end the app.
  func testWithoutTheTextInInfoPlistNobodyIsAsked() async {
    let phone = FakePhone(.notDetermined, answer: .authorized, hasUsageText: false)
    let status = await Tracking(phone: phone).request()
    XCTAssertEqual(status, .notDetermined)
    XCTAssertEqual(phone.entries, ["warn"])
  }

  /// Another part of the app can ask while this call waits.
  func testAnAnswerThatComesDuringTheWaitCounts() async {
    let phone = FakePhone(.notDetermined, answer: .authorized)
    phone.whenActive { phone.set(.denied) }
    let status = await Tracking(phone: phone).request()
    XCTAssertEqual(status, .denied)
    XCTAssertEqual(phone.entries, ["active"])
  }

  func testACallerThatStopsWaitingLeavesNoQuestionBehind() async {
    let phone = FakePhone(.notDetermined, answer: .authorized)
    phone.whenActive { withUnsafeCurrentTask { $0?.cancel() } }
    let status = await Task { await Tracking(phone: phone).request() }.value
    XCTAssertEqual(status, .notDetermined)
    XCTAssertEqual(phone.entries, ["active"])
  }

  /// iOS answered without showing the question, so the app may ask again.
  func testAQuestionThatWasNotShownLeavesTheStatusOpen() async {
    let phone = FakePhone(.notDetermined, answer: .notDetermined)
    var status = await Tracking(phone: phone).request()
    XCTAssertEqual(status, .notDetermined)
    phone.answer(with: .authorized)
    status = await Tracking(phone: phone).request()
    XCTAssertEqual(status, .authorized)
  }

  // MARK: - Files

  func testThePrivacyManifestDeclaresTheIDForTracking() throws {
    var root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
    for _ in 0..<3 { root.deleteLastPathComponent() }
    let data = try Data(contentsOf: root.appendingPathComponent("Sources/AdtoAdId/PrivacyInfo.xcprivacy"))
    let manifest = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, true)
    let types = try XCTUnwrap(manifest["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
    XCTAssertEqual(types.count, 1)
    XCTAssertEqual(types.first?["NSPrivacyCollectedDataType"] as? String, "NSPrivacyCollectedDataTypeDeviceID")
    XCTAssertEqual(types.first?["NSPrivacyCollectedDataTypeLinked"] as? Bool, true)
    XCTAssertEqual(types.first?["NSPrivacyCollectedDataTypeTracking"] as? Bool, true)
  }
}

/// A phone whose user answers as the test says.
private final class FakePhone: TrackingPhone, @unchecked Sendable {
  private struct State {
    var status: AdtoTrackingStatus
    var answer: AdtoTrackingStatus
    var entries: [String] = []
    var whenActive: @Sendable () -> Void = {}
  }

  private let lock = NSLock()
  private var state: State
  private let id: String
  let hasUsageText: Bool

  init(
    _ status: AdtoTrackingStatus, id: String = "", answer: AdtoTrackingStatus = .notDetermined,
    hasUsageText: Bool = true
  ) {
    state = State(status: status, answer: answer)
    self.id = id
    self.hasUsageText = hasUsageText
  }

  private func change<Value>(_ body: (inout State) -> Value) -> Value {
    lock.withLock { body(&state) }
  }

  /// What happened, in order: `active`, `ask`, `warn`, and `id` for a read without the permission.
  var entries: [String] { change { $0.entries } }
  func set(_ status: AdtoTrackingStatus) { change { $0.status = status } }
  func answer(with status: AdtoTrackingStatus) { change { $0.answer = status } }
  func whenActive(_ action: @escaping @Sendable () -> Void) { change { $0.whenActive = action } }

  var status: AdtoTrackingStatus { change { $0.status } }

  var advertisingID: String {
    change { if $0.status != .authorized { $0.entries.append("id") } }
    return id
  }

  func untilActive() async {
    let action = change {
      $0.entries.append("active")
      return $0.whenActive
    }
    action()
  }

  func ask() async {
    change {
      $0.entries.append("ask")
      $0.status = $0.answer
    }
  }

  func warn(_ text: String) { change { $0.entries.append("warn") } }
}
