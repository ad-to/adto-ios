import Foundation
import XCTest

@testable import AdtoSDK

/// `getAttributionData`: from memory, or from the server.
final class AttributionTests: XCTestCase {
  private static let path = "/api/v1/attribution"
  private static let known = "known-1"
  private static let deviceID = "0A1B2C3D-0000-4000-8000-000000000001"
  /// The id in the server's sample answer.
  private static let answered = "00000001-0000-4000-8000-000000000000"

  private static let notFound = FakeServer.Reply.error(404, "install_not_found")

  private static let withoutDeviceID: AdtoConfig = {
    var config = Harness.config
    config.collect = []
    return config
  }()

  /// A later launch of an app whose install is registered. Nothing is in memory.
  private func later(
    _ config: AdtoConfig = Harness.config, installID: String? = known, screen: Bool = true
  ) async -> Harness {
    let h = Harness()
    h.saveSettings()
    var fields: JsonObject = ["package_first_install_ts": .int(1_798_000_000_000)]
    fields["install_id"] = Json(installID)
    h.disk[.install] = SavedInstall.text("tracked", agoMs: 1_000, fields)
    if let installID { h.disk[.sdkState] = #"{"install_id":"\#(installID)"}"# }
    h.server.reply(to: Self.path, .wire("attribution"))
    await h.start(config)
    if screen { await h.sceneActive() }
    h.server.forgetRequests()
    return h
  }

  private func ask(_ h: Harness) async -> Harness.Call<AdtoInstall?> {
    let call = h.call { try await $0.getAttributionData() }
    await h.settle()
    return call
  }

  private func asked(_ h: Harness) -> [[String: String]] { h.server.requests(to: Self.path).map(\.query) }

  private func error(_ call: Harness.Call<AdtoInstall?>) async -> AdtoError? {
    do {
      let install = try await call.value()
      XCTFail("no error but \(String(describing: install))")
      return nil
    } catch {
      return error as? AdtoError
    }
  }

  // MARK: - Where the answer comes from

  func testTheAnswerOfThisProcessIsGivenWithoutARequest() async throws {
    let h = Harness()
    await h.open()
    let install = try await ask(h).value()
    XCTAssertEqual(install?.installId, "00000002-0000-4000-8000-000000000000")
    // It is in the app already, so a no does not take it back.
    try await h.adto.setEnabled(false)
    let afterANo = try await ask(h).value()
    XCTAssertEqual(afterANo, install)
    XCTAssertEqual(asked(h), [])
  }

  func testALaterLaunchAsksByTheDeviceId() async throws {
    let h = await later()
    let install = try await ask(h).value()
    XCTAssertEqual(install?.matched, true)
    XCTAssertEqual(install?.slug, "promo")
    XCTAssertEqual(asked(h), [["device_id": Self.deviceID]])
    let request = h.server.requests(to: Self.path).first
    XCTAssertEqual(request?.method, "GET")
    XCTAssertNil(request?.body)
    XCTAssertNotNil(request?.headers["x-adto-signature"])
    XCTAssertEqual(request?.headers["authorization"], "Bearer \(Harness.config.apiKey)")
    let current = await h.adto.currentInstall
    XCTAssertNil(current, "it is no new answer about the install")
  }

  func testWithoutADeviceIdItAsksByTheInstall() async throws {
    let forbidden = await later(Self.withoutDeviceID)
    let install = try await ask(forbidden).value()
    XCTAssertEqual(install?.matched, true)
    XCTAssertEqual(asked(forbidden), [["install_id": Self.known]])
    XCTAssertFalse(forbidden.device.reads.contains(.deviceID))

    let slow = await later(screen: false)
    _ = slow.device.hold(.deviceID)
    let call = await ask(slow)
    await slow.advance(Core.deviceIDWaitMs - 1)
    XCTAssertEqual(asked(slow), [])
    await slow.advance(1)
    XCTAssertTrue(call.isDone)
    XCTAssertEqual(asked(slow), [["install_id": Self.known]])
  }

  func testWithoutAnyIdNothingIsAsked() async throws {
    let h = await later(Self.withoutDeviceID, installID: nil)
    let install = try await ask(h).value()
    XCTAssertNil(install)
    XCTAssertEqual(h.server.lines, [])
  }

  func testItNeedsNoScreen() async throws {
    let h = await later(screen: false)
    let install = try await ask(h).value()
    XCTAssertEqual(install?.matched, true)
    XCTAssertEqual(h.server.lines, ["GET \(Self.path)"])
  }

  /// Another AdTo SDK can have left the id only there.
  func testBeforeAScreenTheIdInTheFileOfTheInstallIsUsed() async throws {
    let h = await later(Self.withoutDeviceID, screen: false)
    await h.close()
    h.disk[.sdkState] = "{}"
    await h.relaunch()
    // Asked before the phone has told whether the file is its own.
    let dates = h.device.hold(.installDates)
    h.adto.initialize(Self.withoutDeviceID)
    let call = await ask(h)
    XCTAssertFalse(call.isDone)
    dates.release()
    await h.settle()
    let install = try await call.value()
    XCTAssertEqual(install?.matched, true)
    XCTAssertEqual(asked(h), [["install_id": Self.known]])
  }

  /// The answer would be about the other phone.
  func testTheIdThatCameWithABackupIsNotAskedFor() async throws {
    let h = await later(Self.withoutDeviceID, screen: false)
    await h.relaunch()
    h.device.values.installDates?.documentsCreatedMs = 1_798_111_000_000
    let dates = h.device.hold(.installDates)
    h.adto.initialize(Self.withoutDeviceID)
    let call = await ask(h)
    dates.release()
    await h.settle()
    let install = try await call.value()
    XCTAssertNil(install)
    XCTAssertEqual(h.server.lines, [])
  }

  /// The id can be that of another phone, whose backup brought both files along.
  func testAnIdThatNobodyComparedWithThisPhoneIsNotAskedFor() async throws {
    let slow = await later(Self.withoutDeviceID, screen: false)
    await slow.relaunch()
    _ = slow.device.hold(.installDates)
    slow.adto.initialize(Self.withoutDeviceID)
    let call = await ask(slow)
    XCTAssertFalse(call.isDone)
    await slow.advance(10_000)
    let withoutDates = try await call.value()
    XCTAssertNil(withoutDates)
    XCTAssertEqual(slow.server.lines, [])

    // Only a try to register compares such a file.
    let failed = await later(Self.withoutDeviceID, screen: false)
    await failed.relaunch()
    failed.disk[.install] = SavedInstall.text(
      "failed", agoMs: 1_000, ["package_first_install_ts": .int(1_798_000_000_000)])
    failed.adto.initialize(Self.withoutDeviceID)
    let beforeTheTry = try await ask(failed).value()
    XCTAssertNil(beforeTheTry)
    XCTAssertEqual(failed.server.lines, [])
  }

  /// The phone was slow at the start. The next question, or a yes after a no, reads the date again.
  func testADateThatDidNotComeInTimeIsReadAgainInTheSameLaunch() async throws {
    for isOfThisPhone in [true, false] {
      for saysYes in [false, true] {
        let text = "this phone: \(isOfThisPhone), a yes: \(saysYes)"
        let h = await later(Self.withoutDeviceID, screen: false)
        await h.relaunch()
        if !isOfThisPhone { h.device.values.installDates?.documentsCreatedMs = 1_798_111_000_000 }
        _ = h.device.hold(.installDates)
        h.adto.initialize(Self.withoutDeviceID)
        await h.sceneActive()
        await h.advance(5_000)
        var isChecked = await h.core { $0.registrar?.isChecked }
        XCTAssertEqual(isChecked, false, text)

        h.device.hold(.installDates).release()
        if saysYes {
          try await h.adto.setEnabled(false)
          try await h.adto.setEnabled(true)
          await h.settle()
          isChecked = await h.core { $0.registrar?.isChecked }
          XCTAssertEqual(isChecked, true, text)
        }
        let call = await ask(h)
        let install = try await call.value()
        // The answer about another phone's install would be wrong, and this one is only being registered.
        XCTAssertEqual(install == nil, !isOfThisPhone && !saysYes, text)
        isChecked = await h.core { $0.registrar?.isChecked }
        XCTAssertEqual(isChecked, true, text)
        XCTAssertEqual(h.server.installs.count, isOfThisPhone ? 0 : 1, text)
        let id = await h.core { $0.installID }
        XCTAssertEqual(id == Self.known, isOfThisPhone, text)
        XCTAssertFalse(!isOfThisPhone && asked(h).contains(["install_id": Self.known]), text)
      }
    }
  }

  /// The registration goes on by itself, and `installs` tells how it ended.
  func testAQuestionThatFindsTheFileOfAnotherPhoneDoesNotWaitForTheRegistration() async throws {
    let h = await later(Self.withoutDeviceID, screen: false)
    await h.relaunch()
    h.device.values.installDates?.documentsCreatedMs = 1_798_111_000_000
    _ = h.device.hold(.installDates)
    h.adto.initialize(Self.withoutDeviceID)
    await h.sceneActive()
    await h.advance(5_000)
    let heard = h.listenForInstalls()
    h.device.hold(.installDates).release()
    let server = h.server.holdAnswers(to: FakeServer.installs)
    let call = await ask(h)
    XCTAssertTrue(call.isDone, "no time has passed")
    guard call.isDone else { return server.release() }
    let install = try await call.value()
    XCTAssertNil(install)
    XCTAssertEqual(asked(h), [])
    XCTAssertEqual(h.server.installs.count, 1, "it is on its way")
    server.release()
    await h.settle()
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(heard.withLock { $0.count }, 1)
  }

  // MARK: - Collection off

  func testWithCollectionOffNothingIsAsked() async throws {
    for state in [#"{"enabled":false,"install_id":"known-1"}"#, ""] {
      let h = Harness()
      h.disk[.sdkState] = state
      await h.open()
      let install = try await ask(h).value()
      XCTAssertNil(install)
      XCTAssertEqual(h.server.lines, [], state)
    }
    let waiting = Harness()
    await waiting.open(enabled: false)
    let install = try await ask(waiting).value()
    XCTAssertNil(install)
    XCTAssertEqual(waiting.server.lines, [])
  }

  /// A no, and a no with a yes after it, at every place between the steps of the
  /// call. What was asked before a no is answered with nil and changes nothing.
  func testANoAtEveryPlace() async throws {
    for (reply, installID) in [(FakeServer.Reply.wire("attribution"), nil), (Self.notFound, Self.known)] {
      for saysYes in [false, true] {
        var places = Set<Bool>()
        for steps in 0..<200 {
          let h = await later(installID == nil ? Harness.config : Self.withoutDeviceID, installID: installID)
          h.server.reply(to: Self.path, reply)
          let before = h.savedInstall
          h.jobs.pause()
          // Not through `h.call`: the question must be in the queue before the no.
          let reply = AdtoSDK.Reply<AdtoInstall?>()
          h.line.post { $0.core.slots.insight.attribution(reply) }
          var isPastTheEnd = false
          for _ in 0..<steps where !h.jobs.step() { isPastTheEnd = true }
          if isPastTheEnd {
            h.jobs.resume()
            break
          }
          let state = Locked((installID: String?.none, requests: 0))
          h.line.post { [server = h.server] line in
            _ = line.core.setEnabled(false)
            let installID = line.core.installID
            state.withLock { $0 = (installID, server.requests.count) }
            if saysYes { _ = line.core.setEnabled(true) }
          }
          h.jobs.resume()
          await h.settle()
          await h.advance(60_000)
          XCTAssertTrue(reply.isGiven, "\(steps)")
          let install = try await reply.value()?.get()
          let atTheNo = state.withLock { $0 }
          places.insert(atTheNo.installID == installID)
          if installID == nil {
            // The answer and the id go together, and both only before the no.
            XCTAssertEqual(install?.installId, atTheNo.installID, "\(steps)")
            XCTAssertEqual(h.saved("install_id")?.string, atTheNo.installID, "\(steps)")
          } else if atTheNo.installID == Self.known {
            XCTAssertEqual(h.savedInstall, before, "\(steps)")
            XCTAssertEqual(h.saved("install_id"), .string(Self.known), "\(steps)")
          } else {
            // The recovery had begun before the no.
            XCTAssertEqual(h.savedInstall?["recovered_from"], .string(Self.known), "\(steps)")
          }
          XCTAssertNil(h.server.requests.dropFirst(atTheNo.requests).first { $0.path == Self.path }, "\(steps)")
          if !saysYes { XCTAssertEqual(h.server.requests.count, atTheNo.requests, "\(steps)") }
          let permits = await h.core { $0.openPermits }
          XCTAssertEqual(permits, 0)
        }
        XCTAssertEqual(places, [true, false], "the no must come before and after the answer")
      }
    }
  }

  func testANoWhileItWaitsEndsTheCallAtOnce() async throws {
    for place in ["device id", "start", "answer"] {
      let h = await later(installID: nil, screen: false)
      let hold =
        switch place {
        case "device id": h.device.hold(.deviceID)
        case "start": h.server.holdStart(of: Self.path)
        default: h.server.holdAnswers(to: Self.path)
        }
      let call = await ask(h)
      XCTAssertFalse(call.isDone, place)
      try await h.adto.setEnabled(false)
      await h.settle()
      if place != "start" { XCTAssertTrue(call.isDone, place) }
      hold.release()
      await h.settle()
      let install = try await call.value()
      XCTAssertNil(install, place)
      XCTAssertNil(h.saved("install_id"), place)
      XCTAssertEqual(asked(h).count, place == "answer" ? 1 : 0, place)
    }
  }

  // MARK: - What an answer leaves

  func testTheIdOfTheAnswerIsKeptWhenThereIsNone() async throws {
    let h = await later(installID: nil)
    _ = try await ask(h).value()
    XCTAssertEqual(h.saved("install_id"), .string(Self.answered))
    // From now on it is the id of the install.
    await h.relaunch()
    await h.start(Self.withoutDeviceID)
    _ = try await ask(h).value()
    XCTAssertEqual(asked(h), [["install_id": Self.answered]])
  }

  func testTheIdOfTheAnswerDoesNotReplaceOne() async throws {
    let h = await later()
    _ = try await ask(h).value()
    XCTAssertEqual(h.saved("install_id"), .string(Self.known))
  }

  /// By the device id the server can know an earlier install of this phone.
  func testTheIdOfARegistrationThatWasFasterStays() async throws {
    let h = Harness()
    h.saveSettings()
    h.server.reply(to: Self.path, .wire("attribution"))
    let registration = h.server.holdAnswers(to: FakeServer.installs)
    let attribution = h.server.holdAnswers(to: Self.path)
    await h.open()
    let call = await ask(h)
    registration.release()
    await h.settle()
    attribution.release()
    await h.settle()
    XCTAssertTrue(call.isDone)
    XCTAssertEqual(h.saved("install_id"), .string("00000002-0000-4000-8000-000000000000"))
  }

  /// The app was installed again. By the device id the server still knows the install
  /// from before, and events must not name that one.
  func testTheIdOfAnEarlierInstallIsNotKeptBeforeTheRegistrationIsOver() async throws {
    for place in ["no screen yet", "it runs", "it failed"] {
      let h = Harness()
      h.saveSettings()
      h.server.reply(to: Self.path, .wire("attribution"))
      if place == "it failed" { h.server.reply(to: FakeServer.installs, .error(503, "unavailable")) }
      let registration = h.server.holdAnswers(to: FakeServer.installs)
      if place != "it runs" { registration.release() }
      await h.start()
      if place != "no screen yet" { await h.sceneActive() }
      await h.advance(5_000)
      let install = try await ask(h).value()
      XCTAssertEqual(install?.installId, Self.answered, "\(place): the app gets the answer")
      XCTAssertNil(h.saved("install_id"), place)
      let current = await h.core { $0.installID }
      XCTAssertNil(current, place)
    }
  }

  func testAnAnswerWithoutAnIdLeavesNone() async throws {
    for body in [#"{"matched":false}"#, #"{"matched":false,"install_id":""}"#] {
      let h = await later(installID: nil)
      h.server.reply(to: Self.path, .json(body))
      let install = try await ask(h).value()
      XCTAssertEqual(install?.matched, false)
      XCTAssertNil(h.saved("install_id"))
    }
  }

  /// The server lost the install while the answer was on its way. The old id must not
  /// come back: no later report would find it.
  func testAnIdThatWasLostMeanwhileDoesNotComeBack() async throws {
    let h = await later()
    h.server.reply(to: Self.path, .json(#"{"matched":false,"install_id":"\#(Self.known)"}"#))
    let attribution = h.server.holdAnswers(to: Self.path)
    let registration = h.server.holdAnswers(to: FakeServer.installs)
    let call = await ask(h)
    await h.core { $0.slots.install.recover(Self.known) }
    await h.settle()
    attribution.release()
    await h.settle()
    let install = try await call.value()
    XCTAssertEqual(install?.installId, Self.known)
    XCTAssertNil(h.saved("install_id"))
    registration.release()
    await h.settle()
    XCTAssertEqual(h.saved("install_id"), .string("00000002-0000-4000-8000-000000000000"))
  }

  // MARK: - An install the server does not know

  func testAnUnknownInstallIsNil() async throws {
    // By the device id the server says 404 for a phone that it never saw. That is no
    // reason to register again, whatever the code is.
    for reply in [FakeServer.Reply.error(404, "not_found"), Self.notFound] {
      let h = await later()
      h.server.reply(to: Self.path, reply)
      let install = try await ask(h).value()
      XCTAssertNil(install)
      XCTAssertEqual(h.server.installs.count, 0)
      XCTAssertEqual(h.saved("install_id"), .string(Self.known))
    }
    let h = await later(Self.withoutDeviceID)
    h.server.reply(to: Self.path, .error(404, "not_found"))
    let install = try await ask(h).value()
    XCTAssertNil(install)
    XCTAssertEqual(h.server.installs.count, 0)
  }

  /// A gateway whose server is down says 404 too, in whatever words.
  func testA404ThatIsNotFromAdToIsAFailureAndLosesNothing() async throws {
    let h = await later(Self.withoutDeviceID)
    h.server.tellsTime = false
    for reply in [Self.notFound, .error(404, "not_found"), .json("<html>", status: 404), .json("", status: 404)] {
      h.server.reply(to: Self.path, reply)
      let error = await error(await ask(h))
      XCTAssertEqual(error?.type, .network)
      XCTAssertEqual(error?.message, "Failed to fetch attribution: the answer is not from AdTo")
    }
    XCTAssertEqual(h.server.installs.count, 0)
    XCTAssertEqual(h.savedInstall?["status"], .string("tracked"))
    XCTAssertEqual(h.saved("install_id"), .string(Self.known))
  }

  /// Also when it can be read.
  func testAnAnswerThatIsNotFromAdToIsAFailureAndLeavesNoId() async throws {
    let h = await later(installID: nil)
    h.server.tellsTime = false
    let error = await error(await ask(h))
    XCTAssertEqual(error?.type, .network)
    XCTAssertEqual(error?.message, "Failed to fetch attribution: the answer is not from AdTo")
    XCTAssertNil(h.saved("install_id"))
  }

  func testAnInstallThatTheServerLostIsRegisteredAgainOnce() async throws {
    let h = await later(Self.withoutDeviceID)
    h.server.reply(to: Self.path, Self.notFound)
    let hold = h.server.holdAnswers(to: Self.path)
    let calls = [await ask(h), await ask(h)]
    XCTAssertEqual(asked(h), [["install_id": Self.known], ["install_id": Self.known]])
    hold.release()
    await h.settle()
    for call in calls {
      let install = try await call.value()
      XCTAssertNil(install)
    }
    XCTAssertEqual(h.server.installs.map { $0["recovered_from"] }, [.string(Self.known)])
    // Now there is an answer in memory.
    let install = try await ask(h).value()
    XCTAssertEqual(install?.installId, "00000002-0000-4000-8000-000000000000")
    XCTAssertEqual(asked(h).count, 2)
  }

  /// The answer is about the id that was asked for, not about the one of now.
  func testALateAnswerAboutAnOldIdDoesNotLoseTheNewOne() async throws {
    let h = await later(Self.withoutDeviceID)
    h.server.reply(to: Self.path, Self.notFound)
    let hold = h.server.holdAnswers(to: Self.path)
    let call = await ask(h)
    await h.core { $0.slots.install.recover(Self.known) }
    await h.settle()
    hold.release()
    await h.settle()
    let install = try await call.value()
    XCTAssertNil(install)
    XCTAssertEqual(h.server.installs.count, 1)
    XCTAssertEqual(h.saved("install_id"), .string("00000002-0000-4000-8000-000000000000"))
  }

  // MARK: - Failures

  func testAFailureIsAnErrorThatNamesNobody() async {
    let h = await later()
    h.server.reply(to: Self.path, .fails(.dns, "no such host"))
    let offline = await error(await ask(h))
    XCTAssertEqual(offline?.type, .network)
    XCTAssertEqual(offline?.message, "Network error: no such host")

    h.server.reply(to: Self.path, .json("{}", delayMs: 40_000))
    let call = await ask(h)
    await h.advance(ApiCall.timeoutMs)
    let late = await error(call)
    XCTAssertEqual(late?.message, "Failed to fetch attribution: request timed out")

    h.server.reply(to: Self.path, .error(503, "unavailable"))
    let refused = await error(await ask(h))
    XCTAssertEqual(refused?.type, .api)
    XCTAssertEqual(refused?.statusCode, 503)
    XCTAssertEqual(refused?.code, "unavailable")

    // An answer about something else must not read as "no link brought this install".
    h.server.reply(to: Self.path, .json(#"{"ok":true}"#))
    let other = await error(await ask(h))
    XCTAssertEqual(other?.type, .unknown)
    h.server.tellsTime = false
    let between = await error(await ask(h))
    XCTAssertEqual(between?.type, .network)
    XCTAssertEqual(h.saved("install_id"), .string(Self.known))
    XCTAssertEqual(h.server.installs.count, 0)
  }

  func testACancelledCallerGetsNoAnswerAndTheRestGoesOn() async throws {
    let h = await later(installID: nil)
    let hold = h.server.holdAnswers(to: Self.path)
    let adto = h.adto
    let caller = Task { try await adto.getAttributionData() }
    while h.server.requests(to: Self.path).isEmpty {
      await Task.yield()
      await h.settle()
    }
    caller.cancel()
    do {
      _ = try await limited { try await caller.value }
      XCTFail("it was cancelled")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    hold.release()
    await h.settle()
    XCTAssertEqual(h.saved("install_id"), .string(Self.answered))
  }

  /// The process ends while the server is asked. The next one starts from what was
  /// there before.
  func testAProcessThatEndsWhileItWaitsLeavesNothing() async throws {
    let h = await later(Self.withoutDeviceID)
    h.server.reply(to: Self.path, Self.notFound, .wire("attribution"))
    let hold = h.server.holdAnswers(to: Self.path)
    let before = h.savedInstall
    _ = await ask(h)
    await h.close()
    hold.release()
    await h.settle()
    XCTAssertEqual(h.savedInstall, before)
    await h.relaunch()
    await h.start(Self.withoutDeviceID)
    let install = try await ask(h).value()
    XCTAssertEqual(install?.matched, true)
    XCTAssertEqual(asked(h), [["install_id": Self.known]])
  }
}
