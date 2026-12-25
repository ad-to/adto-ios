import Foundation
import XCTest

@testable import AdtoSDK

final class SdkStateStoreTests: XCTestCase {
  private let disk = FakeDisk()
  private let log = FakeLog()

  /// What the next launch sees.
  private func reopened() -> SdkStateStore {
    let store = SdkStateStore(files: disk, log: log)
    store.load()
    return store
  }

  private let open = LastOpen(
    slug: "spring", clickID: "click_0001", openedAtMs: 1_798_200_000_123, clockGapMs: -3_600_000)

  // MARK: - The file

  /// Other AdTo SDKs read this file, and a damaged one is most likely to keep its
  /// start.
  func testTheFileHasTheChoiceFirstAndLeavesOutWhatIsNotKnown() throws {
    let store = reopened()
    store.setInstallID("install-1")
    XCTAssertEqual(disk[.sdkState], #"{"install_id":"install-1"}"#)
    store.setPingDay("2026-12-25")
    store.setLastOpen(open)
    store.setCustomer("user/42", identifyKey: #"["user/42",null]"#)
    try store.save(choice: true)
    XCTAssertEqual(
      disk[.sdkState],
      #"{"enabled":true,"customer_id":"user/42","install_id":"install-1","last_identify":"[\"user/42\",null]","#
        + #""last_open":{"slug":"spring","click_id":"click_0001","opened_at":"2026-12-25T12:00:00.123Z","#
        + #""clock_gap_ms":-3600000},"ping_day":"2026-12-25"}"#)
  }

  func testEverythingIsThereAtTheNextLaunch() throws {
    let store = reopened()
    store.setInstallID("install-1")
    store.setPingDay("2026-12-25")
    store.setLastOpen(open)
    store.setCustomer("user-42", identifyKey: "k1")
    let next = reopened()
    XCTAssertNil(next.choice)
    XCTAssertFalse(next.isDenied)
    XCTAssertEqual(next.installID, "install-1")
    XCTAssertEqual(next.pingDay, "2026-12-25")
    XCTAssertEqual(next.lastOpen, open)
    XCTAssertEqual(next.customerID, "user-42")
    XCTAssertEqual(next.lastIdentify, "k1")
  }

  func testNothingIsWrittenThatIsThereAlready() {
    let store = reopened()
    store.setInstallID("install-1")
    store.setPingDay("2026-12-25")
    store.setLastOpen(open)
    store.setCustomer("user-42", identifyKey: "k1")
    disk.forgetOperations()
    store.setInstallID("install-1")
    store.setPingDay("2026-12-25")
    store.setLastOpen(open)
    store.setCustomer("user-42", identifyKey: "k1")
    XCTAssertEqual(disk.operations, [])
  }

  // MARK: - A no

  func testANoForgetsThePersonAndKeepsTheInstall() throws {
    let store = reopened()
    store.setInstallID("install-1")
    store.setPingDay("2026-12-25")
    store.setLastOpen(open)
    store.setCustomer("user-42", identifyKey: "k1")
    try store.save(choice: false)
    XCTAssertEqual(disk[.sdkState], #"{"enabled":false,"install_id":"install-1","ping_day":"2026-12-25"}"#)
    XCTAssertNil(store.customerID)
    XCTAssertNil(store.lastIdentify)
    XCTAssertNil(store.lastOpen)

    // Nothing of a person comes in under a no, and an install that was sent
    // before it does.
    store.setCustomer("user-43", identifyKey: "k2")
    store.setLastOpen(open)
    store.setInstallID("install-2")
    XCTAssertNil(store.customerID)
    XCTAssertNil(store.lastOpen)
    XCTAssertEqual(disk[.sdkState], #"{"enabled":false,"install_id":"install-2","ping_day":"2026-12-25"}"#)
    XCTAssertEqual(reopened().choice, false)
  }

  /// An older SDK left the customer in a file that says no.
  func testAFileThatSaysNoAndNamesTheCustomerIsCleaned() throws {
    for field in [#""customer_id":"old""#, #""last_identify":"k""#, #""last_open":{"slug":"s"}"#] {
      disk[.sdkState] = #"{"enabled":false,"install_id":"install-1",\#(field)}"#
      let store = reopened()
      XCTAssertNil(store.customerID)
      XCTAssertNil(store.lastIdentify)
      try store.clearOldContext()
      XCTAssertEqual(disk[.sdkState], #"{"enabled":false,"install_id":"install-1"}"#, field)
    }
    disk.forgetOperations()
    let clean = reopened()
    try clean.clearOldContext()
    XCTAssertEqual(disk.operations, [.read(.logout), .read(.sdkState)], "there was nothing to clean")
  }

  func testANoIsTriedTwiceAndThenNotedAsALogout() throws {
    let store = reopened()
    store.setCustomer("user-42", identifyKey: "k1")
    disk.failWrites(of: .sdkState)
    disk.forgetOperations()
    XCTAssertThrowsError(try store.save(choice: false))
    XCTAssertEqual(disk.operations, [.write(.sdkState), .write(.sdkState), .write(.logout)])
    XCTAssertTrue(store.isDenied, "it counts all the same")

    // The next launch finds the old file.
    disk.failWrites(of: .sdkState, false)
    let next = reopened()
    XCTAssertNil(next.choice)
    XCTAssertNil(next.customerID)
    XCTAssertNil(next.lastIdentify)
    XCTAssertNil(disk[.logout])
    XCTAssertEqual(disk[.sdkState]?.contains("user-42"), false)
  }

  func testAYesThatCannotBeSavedIsNoError() throws {
    let store = reopened()
    disk.failWrites(of: .sdkState)
    disk.forgetOperations()
    XCTAssertNoThrow(try store.save(choice: true))
    XCTAssertEqual(store.choice, true)
    XCTAssertEqual(disk.operations, [.write(.sdkState)])
    XCTAssertNil(disk[.logout])
  }

  // MARK: - A file that can't be read

  /// Nothing is written over it, whatever the SDK learns meanwhile.
  func testAnUnreadableFileIsLeftAloneUntilTheAppAnswers() throws {
    let saved = #"{"enabled":false,"install_id":"kept"}"#
    disk[.sdkState] = saved
    disk.failReads(of: .sdkState)
    let store = reopened()
    XCTAssertTrue(store.isUnreadable)
    XCTAssertTrue(store.isDenied)
    store.setInstallID("other")
    store.setPingDay("2026-12-20")
    store.setCustomer("c")
    store.setLastOpen(open)
    XCTAssertEqual(disk[.sdkState], saved)
    XCTAssertFalse(store.reload(), "it is still locked")

    disk.failReads(of: .sdkState, false)
    XCTAssertTrue(store.reload())
    XCTAssertEqual(store.choice, false)
    XCTAssertEqual(store.installID, "kept")
    XCTAssertFalse(store.reload(), "there is nothing left to find out")
  }

  func testNoReadCountsAfterAnAnswer() throws {
    disk[.sdkState] = #"{"enabled":true}"#
    disk.failReads(of: .sdkState)
    let store = reopened()
    store.answerUnreadable()
    disk.failReads(of: .sdkState, false)
    XCTAssertFalse(store.reload())
    XCTAssertTrue(store.isUnreadable)
    try store.save(choice: true)
    XCTAssertFalse(store.isUnreadable)
  }

  func testAFieldOfAnotherTypeDoesNotHideTheChoice() {
    disk[.sdkState] = #"{"enabled":true,"customer_id":7,"install_id":[],"last_open":"x","ping_day":{}}"#
    let store = reopened()
    XCTAssertEqual(store.choice, true)
    XCTAssertNil(store.customerID)
    XCTAssertNil(store.installID)
    XCTAssertNil(store.lastOpen)
    XCTAssertEqual(log.warnings, [])
  }

  // MARK: - Logout

  func testALogoutThatCouldNotBeWrittenIsWrittenAtTheNextRead() throws {
    disk[.sdkState] = #"{"enabled":true,"customer_id":"old","last_identify":"k","install_id":"i"}"#
    disk.failReads(of: .sdkState)
    let store = reopened()
    disk.failWrites(of: .logout)
    store.recordLogout()
    XCTAssertNil(disk[.logout])
    disk.failWrites(of: .logout, false)
    XCTAssertFalse(store.reload())
    XCTAssertEqual(disk[.logout], "{}")

    disk.failReads(of: .sdkState, false)
    XCTAssertTrue(store.reload())
    XCTAssertNil(store.customerID)
    XCTAssertEqual(disk[.sdkState], #"{"enabled":true,"install_id":"i"}"#)
    XCTAssertNil(disk[.logout])
  }

  /// The file still names the customer, and the next launch would go on with them.
  func testALogoutThatCouldNotBeSavedIsNoted() {
    let store = reopened()
    store.setCustomer("old", identifyKey: "k")
    disk.failWrites(of: .sdkState)
    disk.forgetOperations()
    store.setCustomer(nil)
    XCTAssertEqual(disk.operations, [.write(.sdkState), .write(.logout)])
    store.setCustomer("unsaved")
    XCTAssertEqual(disk[.logout], "{}", "a new customer who can't be saved either changes nothing")
    disk.failWrites(of: .sdkState, false)
    XCTAssertEqual(disk[.sdkState]?.contains("old"), true)

    let next = reopened()
    XCTAssertNil(next.customerID)
    XCTAssertNil(next.lastIdentify)
    XCTAssertEqual(disk[.sdkState]?.contains("old"), false)
    XCTAssertNil(disk[.logout])
  }

  func testACustomerAfterALogoutThatCouldNotBeSavedIsKept() {
    let store = reopened()
    store.setCustomer("old")
    disk.failWrites(of: .sdkState)
    store.setCustomer(nil)
    disk.failWrites(of: .sdkState, false)
    store.setCustomer("new")
    XCTAssertNil(disk[.logout])
    XCTAssertEqual(reopened().customerID, "new")
  }

  func testACustomerWhoCannotBeSavedIsNoLogout() {
    let store = reopened()
    disk.failWrites(of: .sdkState)
    store.setCustomer("new")
    XCTAssertNil(disk[.logout])
  }

  /// Else the next customer would be logged out at the next launch.
  func testAMarkerThatCouldNotBeDeletedIsDeletedAtTheNextWrite() {
    disk[.sdkState] = #"{"customer_id":"old"}"#
    disk[.logout] = "{}"
    disk.failDeletes(of: .logout)
    let store = reopened()
    XCTAssertNil(store.customerID)
    XCTAssertEqual(disk[.logout], "{}")
    disk.failDeletes(of: .logout, false)
    store.setCustomer("new")
    XCTAssertNil(disk[.logout])
    XCTAssertEqual(reopened().customerID, "new")
  }

  /// A folder that can't be reached at all says nothing about a logout.
  func testAMarkerThatCouldNotBeReadOnceIsNoLogoutLater() {
    disk[.sdkState] = #"{"enabled":true,"customer_id":"c"}"#
    disk.failReads(of: .sdkState)
    disk.failReads(of: .logout)
    let store = reopened()
    disk.failReads(of: .sdkState, false)
    disk.failReads(of: .logout, false)
    XCTAssertTrue(store.reload())
    XCTAssertEqual(store.customerID, "c")
  }

  // MARK: - The last link

  func testOnlyAClickIdOfTheServersFormIsKept() {
    for (text, isOne) in [
      ("click_01", true), ("A-z0_9--", true), (String(repeating: "a", count: 32), true), ("short_1", false),
      (String(repeating: "a", count: 33), false), ("click 001", false), ("clickid\u{e9}", false), ("", false),
    ] {
      XCTAssertEqual(LastOpen.isClickID(text), isOne, text)
      disk[.sdkState] = #"{"last_open":{"slug":"s","click_id":"\#(text)","opened_at":"2026-12-25T12:00:00.123456Z"}}"#
      let store = reopened()
      XCTAssertEqual(store.lastOpen?.clickID, isOne ? text : nil)
      XCTAssertEqual(store.lastOpen?.openedAtMs, 1_798_200_000_123)
    }
    for damaged in [#"{"slug":""}"#, #"{"slug":"s"}"#, #"{"slug":"s","opened_at":"soon"}"#, "7"] {
      disk[.sdkState] = #"{"last_open":\#(damaged)}"#
      XCTAssertNil(reopened().lastOpen, damaged)
    }
  }
}
