import Foundation
import XCTest

@testable import AdtoSDK

/// The SDK goes on from files that the Flutter SDK wrote. See
/// `Tests/FlutterState/README.md`.
final class FlutterStateTests: XCTestCase {
  private let parent = FileManager.default.temporaryDirectory
    .appendingPathComponent("adto-flutter-\(UUID().uuidString)", isDirectory: true)
  private var folder: URL { parent.appendingPathComponent(StateDirectory.name) }

  override func tearDown() {
    try? FileManager.default.removeItem(at: parent)
  }

  /// The SDK on a copy of the folder, a minute after the files were written.
  private func open(_ name: String, wiring: Wiring = .standIns) async throws -> Harness {
    try? FileManager.default.removeItem(at: parent)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let written = Repository.root.appendingPathComponent("Tests/FlutterState/\(name)")
    try FileManager.default.copyItem(at: written, to: folder)
    let h = Harness(wiring: wiring, files: StateDirectory(parent: parent, excludeFromBackup: { _ in true }))
    let install = try XCTUnwrap(Json(try Data(contentsOf: file(.install)))?.object)
    // This file has the phone's own time, two hours ahead of UTC.
    let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 7_200))
    let writtenAt = try XCTUnwrap(install["attempted_at"]?.string.flatMap { IsoTime.ms($0, zone: zone) })
    h.time.moveWallClock(byMs: writtenAt + 60_000 - h.time.wallMs())
    await h.start()
    return h
  }

  private func file(_ file: StateFile) -> URL { folder.appendingPathComponent(file.rawValue) }
  private func json(_ file: StateFile) throws -> JsonObject {
    try XCTUnwrap(Json(try Data(contentsOf: self.file(file)))?.object)
  }

  func testARegisteredInstallGoesOn() async throws {
    let lines = try Repository.text("Tests/FlutterState/registered/.adto_event_queue.jsonl").split(separator: "\n")
    let queued = lines.compactMap { Json(String($0))?.object }
    guard queued.count == 3 else { return XCTFail("three events were waiting") }
    let h = try await open("registered")
    await h.sceneActive()

    XCTAssertEqual(h.server.requests(to: "/api/v1/app-installs").count, 0)
    let body = try XCTUnwrap(h.server.requests(to: "/api/v1/events").first?.body?.object)
    XCTAssertEqual(body["install_id"], .string("00000002-0000-4000-8000-000000000000"))
    let sent = body["events"]?.array?.compactMap(\.object) ?? []
    XCTAssertEqual(sent.map { $0["client_event_id"] }, queued.map { $0["client_event_id"] })
    XCTAssertEqual(sent, queued, "nothing about them changed")
    XCTAssertEqual(try Data(contentsOf: file(.eventQueue)), Data())

    // The same customer and the same last link in a new event.
    h.adto.trackEvent("later")
    await h.settle()
    let later = try json(.eventQueue)
    XCTAssertEqual(later["customer_id"], .string("customer-1"))
    XCTAssertEqual(later["open_slug"], .string("spring"))
    XCTAssertEqual(
      later["open_at"]?.string.flatMap { IsoTime.ms($0) }, queued[0]["open_at"]?.string.flatMap { IsoTime.ms($0) })
    let (lastIdentify, pingDay) = await h.core { ($0.state.lastIdentify, $0.state.pingDay) }
    XCTAssertEqual(lastIdentify, #"["customer-1","Ada Example","ada@example.com",null]"#)
    XCTAssertNotNil(pingDay)
  }

  func testASavedNoCounts() async throws {
    // Also with what the process had no time to delete.
    for left in [Data(), try Repository.data("Tests/FlutterState/registered/.adto_event_queue.jsonl")] {
      let h = try await open("saved-no")
      try left.write(to: file(.eventQueue))
      await h.relaunch()
      await h.open()
      h.adto.trackEvent("while_off")
      await h.advance(120_000)
      XCTAssertEqual(h.server.lines, [])
      XCTAssertFalse(FileManager.default.fileExists(atPath: file(.eventQueue).path))
      let state = try json(.sdkState)
      XCTAssertEqual(state["enabled"], .bool(false))
      XCTAssertEqual(state["install_id"], .string("00000002-0000-4000-8000-000000000000"))
    }
  }

  // MARK: - The install

  func testARegisteredInstallIsNotRegisteredAgain() async throws {
    let h = try await open("registered", wiring: .installAndStandIns)
    let before = try json(.install)
    await h.sceneActive()
    await h.advance(120_000)
    XCTAssertEqual(h.server.installs.count, 0)
    XCTAssertEqual(try json(.install), before)
  }

  /// Older versions kept the id in the file of the install only.
  func testAnIdThatOnlyTheFileOfTheInstallHasIsTakenOver() async throws {
    let h = try await open("registered", wiring: .installAndStandIns)
    var state = try json(.sdkState)
    let id = try XCTUnwrap(state["install_id"])
    state["install_id"] = nil
    try Json.object(state).data.write(to: file(.sdkState))
    try Data().write(to: file(.eventQueue))
    await h.relaunch()
    await h.open()
    XCTAssertEqual(try json(.sdkState)["install_id"], id)
    h.adto.trackEvent("later")
    _ = h.call { await $0.flush() }
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 0)
    XCTAssertEqual(h.server.requests(to: "/api/v1/events").last?.body?.object?["install_id"], id)
  }

  func testAYesAfterASavedNoDoesNotRegisterAgain() async throws {
    let h = try await open("saved-no", wiring: .installAndStandIns)
    await h.sceneActive()
    XCTAssertEqual(h.server.lines, [])
    try await h.adto.setEnabled(true)
    await h.advance(120_000)
    XCTAssertEqual(h.server.installs.count, 0)
  }

  func testAnInstallThatIsStillOpenGoesOnWithItsId() async throws {
    let h = try await open("waiting-install", wiring: .installAndStandIns)
    let before = try json(.install)
    await h.sceneActive()
    guard h.server.installs.count == 1 else { return XCTFail("\(h.server.installs.count) requests") }
    let body = h.server.installs[0]
    XCTAssertEqual(body["install_attempt_id"], before["install_attempt_id"])
    XCTAssertEqual(body["attempt"], .int(3))
    XCTAssertEqual(body["previous_error"], .string("http_503:down"))
    let after = try json(.install)
    XCTAssertEqual(after["status"], .string("tracked"))
    XCTAssertEqual(after["install_id"], .string("00000002-0000-4000-8000-000000000000"))
    // The Flutter SDK finds each of its keys, but for the reason that is gone.
    for (key, value) in before.pairs where key != "last_error" {
      XCTAssertEqual(after[key]?.string == nil, value.string == nil, key)
    }
    XCTAssertNil(after["last_error"])
  }

  /// The Flutter SDK reads the file that this one writes: the same keys, the same
  /// kinds of values.
  func testTheStateIsWrittenInTheSameForm() async throws {
    let h = try await open("registered")
    let before = try json(.sdkState)
    await h.core { $0.state.setPingDay("2030-01-01") }
    var after = try json(.sdkState)
    XCTAssertEqual(after["ping_day"], .string("2030-01-01"))
    after["ping_day"] = before["ping_day"]
    for (key, value) in before.pairs where key != "last_open" { XCTAssertEqual(after[key], value, key) }
    XCTAssertEqual(after["last_open"]?.object?["slug"], .string("spring"))
    XCTAssertEqual(
      after["last_open"]?.object?["opened_at"]?.string.flatMap { IsoTime.ms($0) },
      before["last_open"]?.object?["opened_at"]?.string.flatMap { IsoTime.ms($0) })
    XCTAssertEqual(after.pairs.count, before.pairs.count)
  }
}
