import Foundation
import XCTest

@testable import AdtoSDK

final class StateDirectoryTests: XCTestCase {
  private let parent = FileManager.default.temporaryDirectory
    .appendingPathComponent("adto-state-\(UUID().uuidString)", isDirectory: true)
  private let excluded = Locked<[String]>([])
  private var state: StateDirectory!
  private var folder: URL { parent.appendingPathComponent("adto") }

  override func setUp() {
    state = StateDirectory(
      parent: parent,
      excludeFromBackup: { [excluded] path in
        excluded.withLock { $0.append(path) }
        return true
      })
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: parent)
  }

  private func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
  }

  /// Existing users have their state under these names.
  func testTheNamesNeverChange() {
    XCTAssertEqual(StateDirectory.name, "adto")
    XCTAssertEqual(
      StateFile.allCases.map(\.rawValue),
      [
        ".adto_install.json", ".adto_sdk_state.json", ".adto_logout.json", ".adto_sdk_config.json",
        ".adto_event_queue.jsonl",
      ])
    XCTAssertEqual(DeviceID.account, "device_id")
  }

  func testWritesReadsAndDeletes() async throws {
    let missing = try await state.read(.install)
    XCTAssertNil(missing)
    try await state.write(Data("one, a longer text".utf8), to: .install)
    try await state.write(Data("two".utf8), to: .install)
    let saved = try await state.read(.install)
    XCTAssertEqual(saved, Data("two".utf8))
    XCTAssertEqual(try names(), [".adto_install.json"])
    XCTAssertEqual(Set(excluded.withLock { $0 }), [folder.path])

    try await state.delete(.install)
    try await state.delete(.install)
    let deleted = try await state.read(.install)
    XCTAssertNil(deleted)
    XCTAssertEqual(try names(), [])
  }

  func testReadsAFileOfAnotherAdtoSDKAsItIs() async throws {
    // Cut short inside a letter: the caller decides what it still says.
    let content = Data("{\"enabled\":false,\"customer_id\":\"\u{e9}".utf8.dropLast())
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try content.write(to: folder.appendingPathComponent(".adto_sdk_state.json"))
    let read = try await state.read(.sdkState)
    XCTAssertEqual(read, content)
  }

  /// "Nothing saved" would turn collection on for a user who said no.
  func testAFileThatCannotBeReadIsNotAMissingFile() async throws {
    try FileManager.default.createDirectory(
      at: folder.appendingPathComponent(".adto_sdk_state.json"), withIntermediateDirectories: true)
    await assertThrows { _ = try await self.state.read(.sdkState) }

    let nowhere = StateDirectory(parent: nil, excludeFromBackup: { _ in true })
    await assertThrows { _ = try await nowhere.read(.sdkState) }
    await assertThrows { try await nowhere.write(Data(), to: .sdkState) }
    await assertThrows { try await nowhere.delete(.sdkState) }
  }

  func testAFailedWriteLeavesTheOldFile() async throws {
    try await state.write(Data("old".utf8), to: .eventQueue)
    // A folder with something in it, where the new file is prepared.
    let temporary = folder.appendingPathComponent(".adto_event_queue.jsonl.tmp")
    try FileManager.default.createDirectory(
      at: temporary.appendingPathComponent("x"), withIntermediateDirectories: true)
    await assertThrows { try await self.state.write(Data("new".utf8), to: .eventQueue) }
    let saved = try await state.read(.eventQueue)
    XCTAssertEqual(saved, Data("old".utf8))
  }

  func testDeletingAlsoRemovesWhatAnInterruptedWriteLeft() async throws {
    try await state.write(Data("events".utf8), to: .eventQueue)
    try Data("events".utf8).write(to: folder.appendingPathComponent(".adto_event_queue.jsonl.tmp"))
    try await state.delete(.eventQueue)
    XCTAssertEqual(try names(), [])
  }

  func testWritesAgainAfterTheFolderWasDeleted() async throws {
    try await state.write(Data("one".utf8), to: .install)
    try FileManager.default.removeItem(at: folder)
    try await state.write(Data("two".utf8), to: .install)
    let saved = try await state.read(.install)
    XCTAssertEqual(saved, Data("two".utf8))
  }

  private func assertThrows(_ work: () async throws -> Void, line: UInt = #line) async {
    do {
      try await work()
      XCTFail("nothing was thrown", line: line)
    } catch {}
  }
}
