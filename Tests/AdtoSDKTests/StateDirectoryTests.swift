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

  func testWritesReadsAndDeletes() throws {
    let missing = try state.read(.install)
    XCTAssertNil(missing)
    try state.write(Data("one, a longer text".utf8), to: .install)
    try state.write(Data("two".utf8), to: .install)
    let saved = try state.read(.install)
    XCTAssertEqual(saved, Data("two".utf8))
    XCTAssertEqual(try names(), [".adto_install.json"])
    XCTAssertEqual(Set(excluded.withLock { $0 }), [folder.path])

    try state.delete(.install)
    try state.delete(.install)
    let deleted = try state.read(.install)
    XCTAssertNil(deleted)
    XCTAssertEqual(try names(), [])
  }

  func testReadsAFileOfAnotherAdtoSDKAsItIs() throws {
    // Cut short inside a letter: the caller decides what it still says.
    let content = Data("{\"enabled\":false,\"customer_id\":\"\u{e9}".utf8.dropLast())
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try content.write(to: folder.appendingPathComponent(".adto_sdk_state.json"))
    let read = try state.read(.sdkState)
    XCTAssertEqual(read, content)
  }

  /// "Nothing saved" would turn collection on for a user who said no.
  func testAFileThatCannotBeReadIsNotAMissingFile() throws {
    try FileManager.default.createDirectory(
      at: folder.appendingPathComponent(".adto_sdk_state.json"), withIntermediateDirectories: true)
    assertThrows { _ = try state.read(.sdkState) }

    let nowhere = StateDirectory(parent: nil, excludeFromBackup: { _ in true })
    assertThrows { _ = try nowhere.read(.sdkState) }
    assertThrows { try nowhere.write(Data(), to: .sdkState) }
    assertThrows { try nowhere.delete(.sdkState) }
  }

  func testAFailedWriteLeavesTheOldFile() throws {
    try state.write(Data("old".utf8), to: .eventQueue)
    // A folder with something in it, where the new file is prepared.
    let temporary = folder.appendingPathComponent(".adto_event_queue.jsonl.tmp")
    try FileManager.default.createDirectory(
      at: temporary.appendingPathComponent("x"), withIntermediateDirectories: true)
    assertThrows { try state.write(Data("new".utf8), to: .eventQueue) }
    let saved = try state.read(.eventQueue)
    XCTAssertEqual(saved, Data("old".utf8))
  }

  func testDeletingAlsoRemovesWhatAnInterruptedWriteLeft() throws {
    try state.write(Data("events".utf8), to: .eventQueue)
    try Data("events".utf8).write(to: folder.appendingPathComponent(".adto_event_queue.jsonl.tmp"))
    try state.delete(.eventQueue)
    XCTAssertEqual(try names(), [])
  }

  func testWritesAgainAfterTheFolderWasDeleted() throws {
    try state.write(Data("one".utf8), to: .install)
    try FileManager.default.removeItem(at: folder)
    try state.write(Data("two".utf8), to: .install)
    let saved = try state.read(.install)
    XCTAssertEqual(saved, Data("two".utf8))
  }

  private func assertThrows(_ work: () throws -> Void, line: UInt = #line) {
    do {
      try work()
      XCTFail("nothing was thrown", line: line)
    } catch {}
  }
}
