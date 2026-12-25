import Foundation
import XCTest

@testable import AdtoSDK

/// The saved choice about collection: a no that can't be saved, a file that can't
/// be read or is damaged, and what an earlier launch left. The same cases as in
/// flutter_adto's `consent_storage_test.dart`. There a read or a write takes time
/// and another call can come in the middle; here each call is one step, so those
/// cases are the two orders of the calls. `ConsentOrderTests` has every order.
final class ConsentStorageTests: XCTestCase {
  private let h = Harness(wiring: .standIns)

  private static let savedNo = #"{"enabled":false,"install_id":"kept"}"#
  private static let savedCustomer =
    #"{"enabled":true,"customer_id":"old-customer","last_identify":"old-key","install_id":"kept"}"#
  private static let leftover = #"{"type":"custom","event_name":"old_event","client_event_id":"old-1"}"# + "\n"

  /// What an earlier launch left: this state and one event that was not sent.
  private func leave(_ state: String?) {
    h.disk[.sdkState] = state
    h.disk[.eventQueue] = Self.leftover
  }

  private var sentEvents: String {
    h.server.requests(to: "/api/v1/events").map { $0.body?.text ?? "" }.joined()
  }
  private var savedChoice: Bool? { h.disk[.sdkState].flatMap { Json($0)?.object?["enabled"]?.bool } }

  private func isEnabled() async -> Bool { await h.core { $0.isEnabled } }

  /// What a call of `setEnabled` ends with: nil, or the text of the error.
  private func answer(_ enabled: Bool, file: StaticString = #filePath, line: UInt = #line) async -> String? {
    let call = h.call { try await $0.setEnabled(enabled) }
    await h.settle()
    XCTAssertTrue(call.isDone, "it must never wait", file: file, line: line)
    do {
      try await call.value()
      return nil
    } catch let error as AdtoError {
      XCTAssertEqual(error.type, .configuration, file: file, line: line)
      return error.message
    } catch {
      return "\(error)"
    }
  }

  private func track(_ name: String) async {
    h.adto.trackEvent(name)
    let flush = h.call { await $0.flush() }
    await h.settle()
    XCTAssertTrue(flush.isDone)
  }

  private func assertSilent(file: StaticString = #filePath, line: UInt = #line) async {
    let isOn = await isEnabled()
    XCTAssertFalse(isOn, file: file, line: line)
    let count = h.server.requests.count
    await track("while_off")
    await h.advance(60_000)
    XCTAssertEqual(h.server.requests.count, count, "\(h.server.lines)", file: file, line: line)
  }

  /// The next launch finds a no: it sends nothing, and a yes brings nothing back.
  private func assertTheNextLaunchIsOff(file: StaticString = #filePath, line: UInt = #line) async {
    await h.relaunch()
    await h.open()
    await assertSilent(file: file, line: line)
    XCTAssertEqual(h.server.lines, [], file: file, line: line)
    XCTAssertEqual(h.disk.events, [], file: file, line: line)
    let customer = await h.core { $0.state.customerID }
    XCTAssertNil(customer, file: file, line: line)
    let error = await answer(true)
    XCTAssertNil(error, file: file, line: line)
    await h.advance(60_000)
    XCTAssertEqual(sentEvents, "", file: file, line: line)
  }

  // MARK: - A no that fails

  func testAFailedNoIsTriedOnceMoreReportedAndStopsDelivery() async {
    await h.open()
    h.adto.identify(customerId: "old-customer")
    await track("sent_before")
    h.adto.trackEvent("before")
    await h.settle()
    h.server.forgetRequests()
    h.disk.failWrites(of: .sdkState)
    h.disk.forgetOperations()
    var error = await answer(false)
    XCTAssertEqual(error, "Could not save the collection opt-out")
    XCTAssertEqual(
      h.disk.operations, [.write(.sdkState), .write(.sdkState), .write(.logout), .delete(.eventQueue)])

    error = await answer(true)
    XCTAssertEqual(error, "Could not save the collection opt-out", "a yes does not overtake the no")
    await assertSilent()
    XCTAssertEqual(h.disk.events, [], "deleted, although the choice could not be saved")

    h.disk.failWrites(of: .sdkState, false)
    error = await answer(true)
    XCTAssertEqual(error, "Could not save the collection opt-out", "the no still has to be saved first")
    error = await answer(false)
    XCTAssertNil(error)
    XCTAssertEqual(savedChoice, false)
    XCTAssertNil(h.disk[.logout])
    error = await answer(true)
    XCTAssertNil(error)
    await track("new_event")
    XCTAssertTrue(sentEvents.contains("new_event"))
    XCTAssertFalse(sentEvents.contains("before"))
  }

  /// The app may never ask again, and the next launch would find the old yes.
  func testANoThatCouldNotBeSavedIsTriedAgainWhenTheAppComesBack() async {
    h.disk[.sdkState] = Self.savedCustomer
    await h.open()
    h.adto.trackEvent("before")
    await h.settle()
    h.disk.failWrites(of: .sdkState)
    var error = await answer(false)
    XCTAssertNotNil(error)
    h.server.forgetRequests()

    await h.becameActive()
    XCTAssertEqual(savedChoice, true, "it still can't be saved")
    error = await answer(true)
    XCTAssertEqual(error, "Could not save the collection opt-out")
    await assertSilent()

    h.disk.failWrites(of: .sdkState, false)
    await h.becameActive()
    XCTAssertEqual(h.disk[.sdkState], #"{"enabled":false,"install_id":"kept"}"#)
    XCTAssertNil(h.disk[.logout])
    await assertSilent()
    h.disk.forgetOperations()
    await h.becameActive()
    XCTAssertEqual(h.disk.operations, [], "it is done")
    await assertTheNextLaunchIsOff()
  }

  /// The same for events that the no could not delete. After that a yes counts.
  func testAYesCountsOnceAReturnHasFinishedTheNo() async {
    for fails in ["save", "delete"] {
      await h.open()
      h.adto.trackEvent("before")
      await h.settle()
      h.disk.failWrites(of: .sdkState, fails == "save")
      h.disk.failDeletes(of: .eventQueue, fails == "delete")
      var error = await answer(false)
      XCTAssertNotNil(error, fails)
      h.disk.failWrites(of: .sdkState, false)
      h.disk.failDeletes(of: .eventQueue, false)
      await h.becameActive()
      XCTAssertEqual(h.disk.events, [], fails)
      let isOff = await isEnabled()
      XCTAssertFalse(isOff, "\(fails): only the app turns it on")
      error = await answer(true)
      XCTAssertNil(error, fails)
      await track("new_event")
      XCTAssertTrue(sentEvents.contains("new_event"), fails)
      XCTAssertFalse(sentEvents.contains("before"), fails)
      await h.relaunch()
    }
  }

  /// The disk still says yes, so the next launch collects. It must not go on with
  /// the customer who said no, or with what they did.
  func testTheLaunchAfterANoThatCouldNotBeSavedKnowsNoCustomer() async {
    h.disk[.sdkState] = Self.savedCustomer
    await h.open()
    h.adto.trackEvent("before")
    await h.settle()
    h.disk.failWrites(of: .sdkState)
    _ = await answer(false)
    h.disk.failWrites(of: .sdkState, false)
    XCTAssertEqual(savedChoice, true)

    await h.relaunch()
    await h.open()
    await track("after")
    XCTAssertTrue(sentEvents.contains("after"))
    XCTAssertFalse(sentEvents.contains("before"))
    XCTAssertFalse(sentEvents.contains("old-customer"))
  }

  func testANoThatIsSavedAtTheSecondTryLetsAYesFollow() async throws {
    await h.start(enabled: false)
    h.adto.trackEvent("before")
    await h.settle()
    h.disk.forgetOperations()
    h.disk.fail(operation: 1)
    let calls = [false, true].map { enabled in h.call { try await $0.setEnabled(enabled) } }
    await h.settle()
    for call in calls { try await call.value() }
    XCTAssertEqual(
      h.disk.operations, [.write(.sdkState), .write(.sdkState), .delete(.eventQueue), .write(.sdkState)])
    let isOn = await isEnabled()
    XCTAssertTrue(isOn)
    await h.sceneActive()
    await h.advance(60_000)
    XCTAssertEqual(sentEvents, "")
  }

  func testAProcessThatEndsBeforeTheQueueIsDeletedLeavesTheNo() async {
    await h.start(enabled: false)
    h.adto.identify(customerId: "before")
    await h.settle()
    // As if the process ended right after the choice was saved.
    let queue = h.disk[.eventQueue]
    _ = await answer(false)
    XCTAssertEqual(savedChoice, false)
    h.disk[.eventQueue] = queue
    XCTAssertEqual(h.disk.events.count, 1)
    await assertTheNextLaunchIsOff()
  }

  func testAQueueThatCannotBeDeletedIsReportedAndDeletedAtTheNextLaunch() async {
    await h.start(enabled: false)
    h.adto.trackEvent("before")
    await h.settle()
    h.disk.failDeletes(of: .eventQueue)
    let failed = "Opt-out saved but could not clear queued events"
    var error = await answer(false)
    XCTAssertEqual(error, failed)
    XCTAssertEqual(savedChoice, false)
    error = await answer(true)
    XCTAssertEqual(error, failed)
    await h.sceneActive()
    await assertSilent()
    XCTAssertEqual(h.disk.events.count, 1)

    // The next launch can't do it either. It stays off and says why.
    await h.relaunch()
    await h.open()
    let left = "Could not clear activity saved before the opt-out"
    let diagnostics = h.call { await $0.diagnostics() }
    await h.settle()
    let startErrors = try? await diagnostics.value().startErrors
    XCTAssertEqual(startErrors, [left])
    error = await answer(true)
    XCTAssertEqual(error, left)
    await assertSilent()
    XCTAssertEqual(h.server.lines, [])

    h.disk.failDeletes(of: .eventQueue, false)
    await assertTheNextLaunchIsOff()
  }

  /// The two things a start has to clean don't depend on each other.
  func testAStartForgetsTheCustomerAlsoWhenTheQueueStays() async {
    leave(#"{"enabled":false,"customer_id":"old-customer"}"#)
    h.disk.failDeletes(of: .eventQueue)
    await h.open()
    XCTAssertEqual(h.disk[.sdkState], #"{"enabled":false}"#)
    leave(#"{"enabled":false,"customer_id":"old-customer"}"#)
    h.disk.failDeletes(of: .eventQueue, false)
    h.disk.failWrites(of: .sdkState)
    await h.relaunch()
    await h.open()
    XCTAssertEqual(h.disk.events, [])
    let error = await answer(true)
    XCTAssertEqual(error, "Could not clear activity saved before the opt-out")
  }

  // MARK: - A choice that can't be read

  /// A launch that must send nothing and leave the disk as it was.
  private func assertClosedLaunch(_ saved: String, file: StaticString = #filePath, line: UInt = #line) async {
    let slugs = Locked([String]())
    let clicks = h.adto.linkClicks
    h.jobs.start { for await click in clicks { slugs.withLock { $0.append(click.slug) } } }
    let warnings = h.log.warnings.count
    await h.start()
    h.adto.receive(URL(string: "https://demo.adto.app/spring")!)
    await h.sceneActive()
    XCTAssertEqual(h.log.warnings.count, warnings + 1, file: file, line: line)
    let isOn = await isEnabled()
    XCTAssertFalse(isOn, file: file, line: line)

    h.adto.identify(customerId: "during")
    h.adto.trackEvent("during")
    h.adto.trackScreenView("during")
    h.adto.trackConversion(revenue: 1)
    let calls = h.call { adto in
      _ = await adto.handleUrl(URL(string: "https://demo.adto.app/summer")!)
      await adto.logout()
      await adto.flush()
    }
    await h.core { core in
      core.state.setInstallID("other")
      core.state.setPingDay("2026-12-20")
    }
    await h.advance(120_000)
    XCTAssertTrue(calls.isDone, file: file, line: line)
    XCTAssertEqual(h.server.lines, [], file: file, line: line)
    XCTAssertEqual(slugs.withLock { $0 }, ["spring", "summer"], file: file, line: line)
    XCTAssertEqual(h.disk[.eventQueue], Self.leftover, file: file, line: line)
    XCTAssertEqual(h.disk[.sdkState], saved, file: file, line: line)
  }

  func testAReadError() async {
    leave(Self.savedNo)
    h.disk.failReads(of: .sdkState)
    await assertClosedLaunch(Self.savedNo)
  }

  func testADamagedFile() async {
    for (number, saved) in [
      "", #"{"enabled":fal"#, "[false]", #"{"enabled":"false","customer_id":"old"}"#, #"{"enabled":null}"#,
    ].enumerated() {
      if number > 0 { await h.relaunch() }
      leave(saved)
      await assertClosedLaunch(saved)
    }
  }

  func testTheNextStartReadsAgainAndHonoursTheNo() async {
    leave(Self.savedNo)
    h.disk.failReads(of: .sdkState)
    await assertClosedLaunch(Self.savedNo)
    h.disk.failReads(of: .sdkState, false)
    await assertTheNextLaunchIsOff()
  }

  func testAYesSendsNewEventsAndNothingFromBefore() async {
    leave(Self.savedNo)
    h.disk.failReads(of: .sdkState)
    await assertClosedLaunch(Self.savedNo)
    let error = await answer(true)
    XCTAssertNil(error)
    await track("new_event")
    XCTAssertTrue(sentEvents.contains("new_event"))
    XCTAssertFalse(sentEvents.contains("old_event"))
    XCTAssertFalse(sentEvents.contains("during"))
    XCTAssertEqual(h.server.requests(to: "/api/v1/app-opens").count, 0, "they came before the answer")
    XCTAssertEqual(savedChoice, true)
  }

  func testANoIsSavedAndDeletesTheQueue() async {
    leave("{")
    await h.open()
    let error = await answer(false)
    XCTAssertNil(error)
    XCTAssertEqual(savedChoice, false)
    XCTAssertEqual(h.disk.events, [])
    await assertSilent()
  }

  func testAYesStaysOffWhenTheOldQueueCannotBeDeleted() async {
    leave("{")
    await h.open()
    h.disk.failDeletes(of: .eventQueue)
    var error = await answer(true)
    XCTAssertEqual(error, "Could not clear queued events")
    let isUnreadable = await h.core { $0.state.isUnreadable }
    XCTAssertTrue(isUnreadable)
    await assertSilent()
    XCTAssertEqual(h.disk[.sdkState], "{")
    h.disk.failDeletes(of: .eventQueue, false)
    error = await answer(true)
    XCTAssertNil(error)
    await h.advance(60_000)
    let isOn = await isEnabled()
    XCTAssertTrue(isOn)
    XCTAssertEqual(sentEvents, "")
  }

  func testTheQueueIsDeletedBeforeTheYesIsSaved() async {
    leave("{")
    await h.open()
    h.disk.forgetOperations()
    _ = await answer(true)
    XCTAssertEqual(Array(h.disk.operations.prefix(2)), [.delete(.eventQueue), .write(.sdkState)])
  }

  func testAFirstLaunchCollects() async {
    await h.open()
    await track("first")
    let isOn = await isEnabled()
    XCTAssertTrue(isOn)
    XCTAssertEqual(h.server.requests(to: "/api/v1/app-installs").count, 1)
    XCTAssertTrue(sentEvents.contains("first"))
    XCTAssertEqual(h.log.warnings, [])
  }

  // MARK: - A file that was cut short

  func testAFileThatWasCutShortAfterANo() async {
    let inACharacter = Data(#"{"enabled":false,"customer_id":"René"#.utf8).dropLast()
    for (number, bytes) in [Data(#"{"enabled":false,"customer_id":"old","install_"#.utf8), inACharacter].enumerated() {
      if number > 0 { await h.relaunch() }
      leave(nil)
      h.disk.put(bytes, in: .sdkState)
      await h.open()
      XCTAssertEqual(h.log.warnings, [])
      await assertSilent()
      XCTAssertEqual(h.disk.events, [])
      XCTAssertEqual(h.disk[.sdkState], #"{"enabled":false}"#, "without the customer that was still in it")
      let error = await answer(true)
      XCTAssertNil(error)
      await h.advance(60_000)
      XCTAssertEqual(sentEvents, "")
    }
  }

  func testAFileThatWasCutShortAfterAYes() async {
    leave(#"{ "enabled" : true,"customer_id":"old","install_"#)
    await h.open(enabled: false)
    let isOn = await isEnabled()
    XCTAssertTrue(isOn)
    XCTAssertTrue(sentEvents.contains("old_event"))
  }

  func testAnEmptyFileStaysOffAndSaysSoAtEveryStart() async {
    leave("")
    for launch in 1...2 {
      if launch > 1 { await h.relaunch() }
      await h.open()
      XCTAssertEqual(h.log.warnings.count, launch)
      XCTAssertEqual(h.log.warnings.last?.hasPrefix("Warning:"), true)
      XCTAssertEqual(h.log.warnings.last?.contains("corrupt"), true)
      await assertSilent()
      XCTAssertEqual(h.disk[.sdkState], "")
      XCTAssertEqual(h.disk[.eventQueue], Self.leftover)
    }
  }

  func testAReadErrorIsWarnedAboutWithoutDebugLogging() async {
    leave(Self.savedNo)
    h.disk.failReads(of: .sdkState)
    await h.open()
    XCTAssertEqual(h.log.warnings.count, 1)
    XCTAssertEqual(h.log.warnings.first?.contains("could not be read"), true)
  }

  /// The first ones say no at the top level, whatever stands around it.
  func testOnlyTheChoiceOfTheOuterObjectCounts() async {
    let bom = "\u{FEFF}"
    for (number, saved) in [
      bom + #"{"nested":{"enabled":true},"enabled":false}"#,
      bom + #"{"enabled":false}"#,
      bom + bom + #"{"enabled":false}"#,
      "\n" + bom + #"{"nested":{"enabled":true},"enabled":false}"#,
      " \r\n\t" + #"{"enabled":false}"#,
      #"{"nested":{"enabled":true},"enabled":false}x"#,
      #"{"was":"a } \" \"enabled\":true","enabled":false,"cus"#,
      #"{"customer_id":"old","enabled":false,"las"#,
      #"{"enabled":false}{"enabled":true}"#,
      #"{"enabled":false}"# + "\u{0}\u{0}",
    ].enumerated() {
      if number > 0 { await h.relaunch() }
      leave(saved)
      await h.open()
      XCTAssertEqual(h.log.warnings, [], saved)
      let choice = await h.core { $0.state.choice }
      XCTAssertEqual(choice, false, saved)
      XCTAssertEqual(h.disk.events, [], saved)
      XCTAssertEqual(h.server.lines, [], saved)
    }
  }

  func testNoChoiceIsTakenFromAnythingElse() async {
    let bom = "\u{FEFF}"
    let texts = [
      bom + #"[{"enabled":true}]"#,
      bom + #""enabled":true"#,
      #"[{"enabled":true}]x"#,
      #"{"nested":{"enabled":true},"cus"#,
      #"{"nested":[{"enabled":true"#,
      #"{"was":"a } b","of":{"enabled":true}"#,
      #"{"enabled":1,"was":{"enabled":true}}x"#,
      #"{"was":"\"enabled\":true"#,
      #"{"x":1}{"enabled":true}"#,
      #""{\"enabled\":true"#,
      "{\"\u{e9}nabled\":true",
      #"{"enabled"true"#,
    ]
    var files = texts.map { Data($0.utf8) }
    for isBigEndian in [false, true] {
      let units = [0xFEFF] + #"{"enabled":true}"#.utf16
      files.append(
        Data(
          units.flatMap { unit in
            let bytes = [UInt8(unit >> 8), UInt8(unit & 255)]
            return isBigEndian ? bytes : bytes.reversed()
          }))
    }
    // A bad byte in a list.
    files.append(Data(#"[{"enabled":true,"customer_id":""#.utf8) + [0xFF] + Data(#""}]"#.utf8))
    for (number, bytes) in files.enumerated() {
      if number > 0 { await h.relaunch() }
      let text = String(decoding: bytes, as: UTF8.self)
      leave(nil)
      h.disk.put(bytes, in: .sdkState)
      await h.open()
      XCTAssertEqual(h.log.warnings.count, number + 1, text)
      XCTAssertEqual(h.log.warnings.last?.contains("corrupt"), true, text)
      await assertSilent()
      XCTAssertEqual(h.disk.data(in: .sdkState), bytes, text)
      XCTAssertEqual(h.disk[.eventQueue], Self.leftover, text)
    }
  }

  func testAYesBehindAByteOrderMark() async {
    leave("\u{FEFF}" + #"{"enabled":true,"customer_id":"old"}"#)
    await h.open()
    XCTAssertEqual(h.log.warnings, [])
    let (isOn, customer) = await h.core { ($0.isEnabled, $0.state.customerID) }
    XCTAssertTrue(isOn)
    XCTAssertEqual(customer, "old")
  }

  // MARK: - Logout while the choice can't be read

  func testALogoutCountsAtTheNextStartThatCanRead() async {
    h.disk[.sdkState] = Self.savedCustomer
    h.disk.failReads(of: .sdkState)
    await h.open()
    let logout = h.call { await $0.logout() }
    h.adto.identify(customerId: "ignored")
    await h.settle()
    XCTAssertTrue(logout.isDone)
    XCTAssertEqual(h.disk[.sdkState], Self.savedCustomer)
    XCTAssertEqual(h.disk[.logout], "{}")

    h.disk.failReads(of: .sdkState, false)
    await h.relaunch()
    await h.open()
    XCTAssertEqual(h.disk[.sdkState], #"{"enabled":true,"install_id":"kept"}"#)
    XCTAssertNil(h.disk[.logout])
    await track("after")
    XCTAssertTrue(sentEvents.contains("after"))
    XCTAssertFalse(sentEvents.contains("old-customer"))
  }

  func testALogoutThatCannotBeSavedCountsAtTheNextStart() async {
    h.disk[.sdkState] = Self.savedCustomer
    await h.open()
    h.disk.failWrites(of: .sdkState)
    let logout = h.call { await $0.logout() }
    await h.settle()
    XCTAssertTrue(logout.isDone)
    h.disk.failWrites(of: .sdkState, false)
    await h.relaunch()
    await h.open()
    await track("after")
    XCTAssertTrue(sentEvents.contains("after"))
    XCTAssertFalse(sentEvents.contains("old-customer"))
  }

  func testACustomerWhoComesAfterANewAnswerIsKept() async {
    h.disk[.sdkState] = Self.savedCustomer
    h.disk.failReads(of: .sdkState)
    await h.open()
    _ = h.call { await $0.logout() }
    await h.settle()
    _ = await answer(true)
    h.adto.identify(customerId: "new-customer")
    await h.settle()
    XCTAssertNil(h.disk[.logout])
    await h.relaunch()
    await h.open()
    let customer = await h.core { $0.state.customerID }
    XCTAssertEqual(customer, "new-customer")
  }

  func testALogoutWhileTheAppComesBackWinsOverTheSavedFile() async {
    for logoutIsFirst in [true, false] {
      leave(Self.savedCustomer)
      h.disk.failReads(of: .sdkState)
      await h.open()
      h.disk.failReads(of: .sdkState, false)
      if !logoutIsFirst { h.starts.becameActive() }
      let logout = h.call { await $0.logout() }
      // Lets the call reach the queue before what follows it.
      if logoutIsFirst { await h.settle() }
      if logoutIsFirst { h.starts.becameActive() }
      await h.settle()
      XCTAssertTrue(logout.isDone)
      let (isUnreadable, customer) = await h.core { ($0.state.isUnreadable, $0.state.customerID) }
      XCTAssertFalse(isUnreadable)
      XCTAssertNil(customer)
      XCTAssertEqual(h.disk[.sdkState]?.contains("old-customer"), false)
      XCTAssertNil(h.disk[.logout])
      await h.relaunch()
    }
  }

  func testAMarkerThatIsThereLogsOutWhetherItCanBeReadOrNot() async {
    for isReadable in [true, false] {
      h.disk[.sdkState] = Self.savedCustomer
      h.disk[.logout] = "{}"
      h.disk.failReads(of: .logout, !isReadable)
      await h.open()
      await track("after")
      XCTAssertTrue(sentEvents.contains("after"))
      XCTAssertFalse(sentEvents.contains("old-customer"))
      XCTAssertEqual(h.disk[.sdkState]?.contains("old-customer"), false)
      await h.relaunch()
    }
  }

  // MARK: - Coming back to the app

  /// Starts while the files are locked, as before the phone's first unlock.
  private func startLocked(_ saved: String) async {
    leave(saved)
    h.disk.failReads(of: .sdkState)
    await h.open()
    XCTAssertEqual(h.server.lines, [])
  }

  func testComingBackFindsANoAndClearsWhatIsLeft() async {
    await startLocked(Self.savedNo)
    await h.becameActive()
    XCTAssertEqual(h.disk[.eventQueue], Self.leftover, "still locked")
    h.disk.failReads(of: .sdkState, false)
    await h.becameActive()
    XCTAssertEqual(h.disk.events, [])
    await assertSilent()
    XCTAssertEqual(h.server.lines, [])
  }

  func testComingBackFindsAYesAndStartsToCollect() async {
    await startLocked(#"{"enabled":true,"customer_id":"old-customer"}"#)
    h.disk.failReads(of: .sdkState, false)
    await h.becameActive()
    let (isOn, customer) = await h.core { ($0.isEnabled, $0.state.customerID) }
    XCTAssertTrue(isOn)
    XCTAssertEqual(customer, "old-customer")
    await track("new_event")
    XCTAssertEqual(h.server.requests(to: "/api/v1/app-installs").count, 1)
    XCTAssertTrue(sentEvents.contains("old_event"))
    XCTAssertTrue(sentEvents.contains("new_event"))
  }

  func testEachReturnReadsOnceUntilItWorks() async {
    await startLocked(Self.savedCustomer)
    h.disk.forgetOperations()
    for _ in 0..<3 { await h.becameActive() }
    XCTAssertEqual(h.disk.operations.filter { $0 == .read(.sdkState) }.count, 3)
    let isOff = await isEnabled()
    XCTAssertFalse(isOff)
    h.disk.failReads(of: .sdkState, false)
    await h.becameActive()
    let isOn = await isEnabled()
    XCTAssertTrue(isOn)
    h.disk.forgetOperations()
    await h.becameActive()
    XCTAssertFalse(h.disk.operations.contains(.read(.sdkState)))
  }

  /// The app said yes, and what was there could not be deleted. A saved yes that
  /// can be read later must not send it.
  func testNoLaterReadStandsInForAYesThatFailed() async {
    for (number, saved) in [Self.savedCustomer, Self.savedNo].enumerated() {
      if number > 0 { await h.relaunch() }
      await startLocked(saved)
      h.disk.failDeletes(of: .eventQueue)
      var error = await answer(true)
      XCTAssertEqual(error, "Could not clear queued events")
      h.disk.failReads(of: .sdkState, false)
      await h.becameActive()
      await assertSilent()
      XCTAssertEqual(h.server.lines, [])
      XCTAssertEqual(h.disk[.sdkState], saved)
      XCTAssertEqual(h.disk[.eventQueue], Self.leftover)

      h.disk.failDeletes(of: .eventQueue, false)
      error = await answer(true)
      XCTAssertNil(error)
      await track("new_event")
      XCTAssertTrue(sentEvents.contains("new_event"))
      XCTAssertFalse(sentEvents.contains("old_event"))
    }
  }

  func testAYesThatFailedCountsAtTheReturnThatCanDelete() async {
    for (number, saved) in [Self.savedCustomer, Self.savedNo].enumerated() {
      if number > 0 { await h.relaunch() }
      await startLocked(saved)
      h.disk.failDeletes(of: .eventQueue)
      let error = await answer(true)
      XCTAssertEqual(error, "Could not clear queued events")
      await h.becameActive()
      let isOff = await isEnabled()
      XCTAssertFalse(isOff)

      h.disk.failReads(of: .sdkState, false)
      h.disk.failDeletes(of: .eventQueue, false)
      await h.becameActive()
      let isOn = await isEnabled()
      XCTAssertTrue(isOn)
      XCTAssertEqual(savedChoice, true)
      await track("new_event")
      XCTAssertTrue(sentEvents.contains("new_event"))
      XCTAssertFalse(sentEvents.contains("old_event"))
    }
  }

  func testAYesThatFailedBeforeTheFirstScreenCountsThere() async {
    leave(Self.savedNo)
    h.disk.failReads(of: .sdkState)
    h.disk.failDeletes(of: .eventQueue)
    await h.start()
    let error = await answer(true)
    XCTAssertEqual(error, "Could not clear queued events")
    h.disk.failReads(of: .sdkState, false)
    h.disk.failDeletes(of: .eventQueue, false)
    await h.sceneActive()
    let isOn = await isEnabled()
    XCTAssertTrue(isOn)
    await track("new_event")
    XCTAssertTrue(sentEvents.contains("new_event"))
    XCTAssertFalse(sentEvents.contains("old_event"))
  }

  func testANoAfterAYesThatFailedIsNotUndoneByAReturn() async {
    await startLocked(Self.savedCustomer)
    h.disk.failDeletes(of: .eventQueue)
    var error = await answer(true)
    XCTAssertEqual(error, "Could not clear queued events")
    h.disk.failReads(of: .sdkState, false)
    h.disk.failDeletes(of: .eventQueue, false)
    error = await answer(false)
    XCTAssertNil(error)
    await h.becameActive()
    let isOff = await isEnabled()
    XCTAssertFalse(isOff)
    XCTAssertEqual(savedChoice, false)
    await assertSilent()
  }

  func testAYesBeforeTheReadDeletesWhatWasStored() async {
    await startLocked(Self.savedCustomer)
    h.disk.failReads(of: .sdkState, false)
    let error = await answer(true)
    XCTAssertNil(error)
    await h.becameActive()
    await track("new_event")
    XCTAssertTrue(sentEvents.contains("new_event"))
    XCTAssertFalse(sentEvents.contains("old_event"))
    XCTAssertFalse(sentEvents.contains("old-customer"))
  }

  func testASecondYesIsNotRefusedForWhatTheFirstOneDid() async throws {
    leave("{")
    await h.open()
    h.disk.forgetOperations()
    let calls = (0..<2).map { _ in h.call { try await $0.setEnabled(true) } }
    await h.settle()
    for call in calls { try await call.value() }
    XCTAssertEqual(h.disk.operations.filter { $0 == .delete(.eventQueue) }.count, 1)
    let isOn = await isEnabled()
    XCTAssertTrue(isOn)
  }

  func testALaterYesCountsAfterAReadAndANo() async {
    for first in [true, false] {
      await startLocked(Self.savedCustomer)
      h.disk.failReads(of: .sdkState, false)
      h.starts.becameActive()
      if first { _ = await answer(true) }
      _ = await answer(false)
      let error = await answer(true)
      XCTAssertNil(error)
      let isOn = await isEnabled()
      XCTAssertTrue(isOn)
      await h.relaunch()
    }
  }

  func testANoWhileTheAppComesBackWinsOverASavedYes() async {
    await startLocked(Self.savedCustomer)
    h.disk.failReads(of: .sdkState, false)
    h.starts.becameActive()
    _ = await answer(false)
    await assertSilent()
    XCTAssertEqual(savedChoice, false)
  }

  func testWhatCannotBeClearedOnComingBackStopsAYes() async {
    await startLocked(Self.savedNo)
    h.disk.failDeletes(of: .eventQueue)
    h.disk.failReads(of: .sdkState, false)
    await h.becameActive()
    var error = await answer(true)
    XCTAssertEqual(error, "Could not clear activity saved before the opt-out")
    await assertSilent()
    h.disk.failDeletes(of: .eventQueue, false)
    error = await answer(false)
    XCTAssertNil(error)
    XCTAssertEqual(h.disk.events, [])
    error = await answer(true)
    XCTAssertNil(error)
  }

  // MARK: - Links and a choice that can't be read

  func testALinkFromBeforeTheChoiceCouldBeReadIsNotReported() async {
    leave(#"{"enabled":true,"install_id":"kept"}"#)
    h.disk.failReads(of: .sdkState)
    await h.start()
    h.adto.receive(URL(string: "https://demo.adto.app/spring")!)
    await h.settle()
    // Readable at the moment of the first screen, when links are worked on.
    h.disk.failReads(of: .sdkState, false)
    await h.sceneActive()
    let isOn = await isEnabled()
    XCTAssertTrue(isOn)
    XCTAssertEqual(h.server.requests(to: "/api/v1/app-opens").count, 0)
    h.adto.receive(URL(string: "https://demo.adto.app/autumn")!)
    await h.settle()
    XCTAssertEqual(h.server.requests(to: "/api/v1/app-opens").map(\.body), [.object(["slug": .string("autumn")])])
  }

  func testALinkFromBeforeAYesOverADamagedFileIsNotReported() async {
    leave("")
    await h.start()
    h.adto.receive(URL(string: "https://demo.adto.app/summer")!)
    _ = await answer(true)
    await h.sceneActive()
    let isOn = await isEnabled()
    XCTAssertTrue(isOn)
    XCTAssertEqual(h.server.requests(to: "/api/v1/app-opens").count, 0)
  }

  // MARK: - A folder that can't be reached

  /// iOS doesn't name the folder, so every file fails. That is not "nothing
  /// saved".
  private func loseTheFolder(_ isLost: Bool) {
    for file in StateFile.allCases {
      h.disk.failReads(of: file, isLost)
      h.disk.failWrites(of: file, isLost)
      h.disk.failDeletes(of: file, isLost)
    }
  }

  func testAFolderThatCannotBeReachedIsNotNothingSaved() async {
    leave(#"{"enabled":false,"customer_id":"old"}"#)
    loseTheFolder(true)
    await h.open()
    await assertSilent()
    XCTAssertEqual(h.server.lines, [])
    loseTheFolder(false)
    await h.becameActive()
    await assertSilent()
    XCTAssertEqual(h.disk[.sdkState], #"{"enabled":false}"#)
    XCTAssertEqual(h.disk.events, [])
  }

  func testASavedYesCollectsOnceTheFolderIsThere() async {
    h.disk[.sdkState] = #"{"enabled":true,"customer_id":"old"}"#
    loseTheFolder(true)
    await h.open()
    // Only in memory: there is nowhere to write it down.
    _ = h.call { await $0.logout() }
    await h.settle()
    loseTheFolder(false)
    await h.becameActive()
    let customer = await h.core { $0.state.customerID }
    XCTAssertNil(customer)
    h.server.reply(to: "/api/v1/events", .error(503, "down"))
    await track("kept")
    XCTAssertEqual(h.disk.events.map { $0["event_name"] }, [.string("kept")])
  }

  func testAYesIsRefusedAndCountsOnceTheFolderIsThere() async {
    h.disk[.sdkState] = #"{"enabled":true,"customer_id":"old"}"#
    loseTheFolder(true)
    await h.open()
    let error = await answer(true)
    XCTAssertEqual(error, "Could not clear queued events")
    await h.becameActive()
    let isOff = await isEnabled()
    XCTAssertFalse(isOff)
    XCTAssertEqual(h.server.lines, [])
    loseTheFolder(false)
    await h.becameActive()
    let isOn = await isEnabled()
    XCTAssertTrue(isOn)
    let customer = await h.core { $0.state.customerID }
    XCTAssertNil(customer, "the yes counts, not what was saved before it")
  }

  func testTheChoiceIsWrittenFirst() async {
    await h.open()
    h.adto.identify(customerId: "user-1")
    _ = await answer(false)
    _ = await answer(true)
    h.adto.identify(customerId: "user-2")
    await h.settle()
    XCTAssertEqual(h.disk[.sdkState]?.hasPrefix(#"{"enabled":true,"#), true)
    XCTAssertEqual(h.disk[.sdkState]?.contains("user-2"), true)
  }
}
