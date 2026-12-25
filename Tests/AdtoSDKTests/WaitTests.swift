import Foundation
import XCTest

@testable import AdtoSDK

/// What jobs wait for besides requests, and how an opt-out ends it: the wait ends,
/// the job goes on and can still write down how its work ended.
final class WaitTests: XCTestCase {
  private let h = Harness(wiring: .standIns)

  override func setUp() async throws {
    await h.start()
  }

  /// Starts a job of the SDK. The answer is there when the job has ended.
  private func job<Value: Sendable>(
    _ work: @escaping @Sendable (AdtoLine, _ generation: Int) async -> Value
  ) async -> Answer<Value> {
    let answer = Answer<Value>()
    h.line.post { line in
      let generation = line.core.generation
      line.core.start { line in answer.give(await work(line, generation)) }
    }
    await h.settle()
    return answer
  }

  /// The value, or a failure instead of a test that waits forever.
  private func value<Value: Sendable>(
    of answer: Answer<Value>, file: StaticString = #filePath, line: UInt = #line
  ) async -> Value? {
    XCTAssertTrue(answer.isGiven, "it still waits", file: file, line: line)
    return answer.isGiven ? await answer.value() : nil
  }

  // MARK: - Sleeps

  func testASleepEndsWithItsTime() async {
    let answer = await job { await $0.sleep(4_000, generation: $1) }
    await h.advance(3_999)
    XCTAssertFalse(answer.isGiven)
    await h.advance(1)
    XCTAssertTrue(answer.isGiven)
    let isOver = await value(of: answer)
    XCTAssertEqual(isOver, true)
  }

  func testANoEndsASleepAndTheJobStillWrites() async throws {
    let answer = await job { line, generation in
      let isOver = await line.sleep(60_000, generation: generation)
      await line.run { $0.core.state.setInstallID("written after the no") }
      return isOver
    }
    XCTAssertEqual(h.time.timersMs.last, 60_000)
    try await h.adto.setEnabled(false)
    await h.settle()
    XCTAssertTrue(answer.isGiven, "without waiting for the time")
    let isOver = await value(of: answer)
    XCTAssertEqual(isOver, false)
    XCTAssertEqual(h.time.timersMs, [], "and no timer is left")
    XCTAssertEqual(h.disk[.sdkState], #"{"enabled":false,"install_id":"written after the no"}"#)
  }

  func testAnOldSleepDoesNotStartAfterANoAndAYes() async throws {
    let generation = await h.core { $0.generation }
    try await h.adto.setEnabled(false)
    let whileOff = await job { line, _ in await line.sleep(1_000, generation: generation) }
    XCTAssertTrue(whileOff.isGiven)
    try await h.adto.setEnabled(true)
    let later = await job { line, _ in await line.sleep(1_000, generation: generation) }
    XCTAssertTrue(later.isGiven)
    let isOver = await value(of: later)
    XCTAssertEqual(isOver, false)
  }

  // MARK: - Reads of the phone

  /// The read is cancelled, so it can't write a new device id to the Keychain
  /// after the no.
  func testANoCancelsAReadAndTheJobGoesOn() async throws {
    let hold = h.device.hold(.deviceID)
    let device = h.device
    let answer = await job { line, generation -> String in
      let id = await line.read(generation: generation) { await device.deviceID(persisted: true) }
      return id ?? "none"
    }
    XCTAssertEqual(hold.waiting, 1)
    try await h.adto.setEnabled(false)
    await h.settle()
    let id = await value(of: answer)
    XCTAssertEqual(id, "none")
    XCTAssertEqual(hold.waiting, 0, "the read itself has ended")
    hold.release()
    await h.settle()
    XCTAssertNil(h.device.values.keychainID)
  }

  /// Some reads of iOS can't be stopped. The wait ends all the same.
  func testANoEndsTheWaitForAReadThatCannotBeCancelled() async throws {
    let never = Answer<String>()
    let answer = await job { line, generation -> String in
      let value = await line.read(generation: generation) {
        await withCheckedContinuation { waiter in Task { waiter.resume(returning: await never.value()) } }
      }
      return value ?? "none"
    }
    XCTAssertFalse(answer.isGiven)
    try await h.adto.setEnabled(false)
    await h.settle()
    XCTAssertTrue(answer.isGiven)
    never.give("too late")
    await h.settle()
  }

  /// Between the start of the job and the read itself there are some steps, and a no can
  /// come before each of them.
  func testANoBeforeTheReadHasBegunStopsIt() async throws {
    for steps in 0..<50 {
      let h = Harness(wiring: .standIns)
      await h.start()
      let answer = Answer<Bool>()
      h.jobs.pause()
      h.line.post { line in
        let generation = line.core.generation
        line.core.start { line in
          answer.give(await line.read(generation: generation) { await line.seams.device.clearPasteboard() })
        }
      }
      var isOver = false
      for _ in 0..<steps where !h.jobs.step() { isOver = true }
      let atTheNo = Locked(0)
      h.line.post { [device = h.device] line in
        _ = line.core.setEnabled(false)
        atTheNo.withLock { $0 = device.answered.count }
      }
      h.jobs.resume()
      await h.settle()
      XCTAssertTrue(answer.isGiven)
      XCTAssertEqual(h.device.answered.count, atTheNo.withLock { $0 }, "after \(steps) steps")
      if isOver { return XCTAssertGreaterThan(steps, 3) }
    }
    XCTFail("the read never ends")
  }

  func testNoReadStartsAfterANo() async throws {
    let generation = await h.core { $0.generation }
    try await h.adto.setEnabled(false)
    let device = h.device
    let answer = await job { line, _ in await line.read(generation: generation) { await device.osVersion() } == nil }
    let isNone = await value(of: answer)
    XCTAssertEqual(isNone, true)
    XCTAssertEqual(h.device.reads, [])
  }

  // MARK: - What several reports say about the phone

  private func deviceID() async -> Answer<String> {
    let answer = Answer<String>()
    h.line.post { line in
      let read = line.core.device.deviceID(generation: line.core.generation)
      line.core.start { _ in answer.give(await read()) }
    }
    await h.settle()
    return answer
  }

  func testTheDeviceIDIsReadOnceForEveryoneWhoAsks() async {
    let hold = h.device.hold(.deviceID)
    let first = await deviceID()
    let second = await deviceID()
    XCTAssertEqual(h.device.reads, [.deviceID])
    hold.release()
    await h.settle()
    let third = await deviceID()
    for answer in [first, second, third] {
      let id = await value(of: answer)
      XCTAssertEqual(id, h.device.values.vendorID)
    }
    XCTAssertEqual(h.device.reads, [.deviceID])
  }

  func testANoEndsTheReadAndAYesReadsAgain() async throws {
    let hold = h.device.hold(.deviceID)
    let first = await deviceID()
    try await h.adto.setEnabled(false)
    await h.settle()
    let none = await value(of: first)
    XCTAssertNil(none)
    try await h.adto.setEnabled(true)
    let second = await deviceID()
    hold.release()
    await h.settle()
    let id = await value(of: second)
    XCTAssertEqual(id, h.device.values.vendorID)
    XCTAssertEqual(h.device.reads, [.deviceID, .deviceID])
  }

  func testAValueThatWasNotThereIsAskedForAgain() async {
    h.device.values.vendorID = nil
    var id = await value(of: deviceID())
    XCTAssertNil(id)
    h.device.values.vendorID = "later"
    id = await value(of: deviceID())
    XCTAssertEqual(id, "later")
  }

  func testTheDeviceIDFollowsTheConfig() async {
    await h.relaunch()
    var config = Harness.config
    config.persistDeviceId = false
    await h.start(config)
    let id = await value(of: deviceID())
    XCTAssertEqual(id, h.device.values.vendorID)
    XCTAssertNil(h.device.values.keychainID, "nothing goes to the Keychain")

    await h.relaunch()
    config.collect = Set()
    await h.start(config)
    let none = await value(of: deviceID())
    XCTAssertNil(none)
  }

  // MARK: - Logout

  func testALogoutForgetsTheCustomerAtOnceAndSendsWhatIsQueued() async {
    h.disk[.sdkState] = #"{"enabled":true,"install_id":"kept"}"#
    await h.relaunch()
    await h.open()
    h.adto.identify(customerId: "user-1")
    h.adto.trackEvent("bought")
    let answers = h.server.holdAnswers(to: "/api/v1/events")
    let logout = h.call { await $0.logout() }
    h.adto.trackEvent("later")
    await h.settle()
    XCTAssertEqual(h.disk[.sdkState], #"{"enabled":true,"install_id":"kept"}"#)
    XCTAssertFalse(logout.isDone)
    answers.release()
    await h.settle()
    XCTAssertTrue(logout.isDone)
    let sent = h.server.requests(to: "/api/v1/events").flatMap { $0.body?.object?["events"]?.array ?? [] }
    XCTAssertEqual(
      sent.map { $0.object?["customer_id"] }.prefix(2), [.string("user-1"), .string("user-1")],
      "queued events keep the customer")
    h.adto.trackEvent("alone")
    await h.settle()
    XCTAssertEqual(h.disk.events.last?["event_name"], .string("alone"))
    XCTAssertNil(h.disk.events.last?["customer_id"])
  }

  func testALogoutAfterANoOnlyAnswers() async throws {
    try await h.adto.setEnabled(false)
    h.disk.forgetOperations()
    let logout = h.call { await $0.logout() }
    await h.settle()
    XCTAssertTrue(logout.isDone)
    XCTAssertEqual(h.disk.operations, [])
    XCTAssertEqual(h.server.lines, [])
  }
}
