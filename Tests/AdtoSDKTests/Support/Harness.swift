import Foundation
import XCTest

@testable import AdtoSDK

/// The whole SDK on a phone, a server and a clock that the test controls.
///
/// ```swift
/// let h = Harness()
/// await h.start()
/// await h.sceneActive()
/// try await h.adto.setEnabled(false)
/// XCTAssertEqual(h.server.lines, [...])
/// ```
///
/// No test sleeps. `settle` ends when everything waits for something that only
/// the test can give, and only `advance` lets time pass.
final class Harness {
  let time = FakeTime()
  let server: FakeServer
  let disk = FakeDisk()
  /// What the SDK reads and writes: `disk`, or a real folder.
  private let files: any StateFiles
  let device = FakeDevice()
  let log = FakeLog()
  let jobs = TestJobs()
  private let wiring: Wiring
  private(set) var process = FakeProcess()
  private(set) var starts = FakeAppStarts()
  private(set) var line: AdtoLine
  private(set) var adto: Adto

  static let config: AdtoConfig = {
    var config = AdtoConfig(apiKey: "adto_0123456789abcdef0123456789abcdef")
    config.baseUrl = "https://api.adto.app"
    config.linkRootDomain = "adto.app"
    return config
  }()

  init(wiring: Wiring = .complete, files: (any StateFiles)? = nil) {
    self.wiring = wiring
    self.files = files ?? disk
    server = FakeServer(time: time)
    line = AdtoLine(
      seams: process.seams(time: time, jobs: jobs, server: server, files: self.files, device: device, log: log),
      wiring: wiring)
    adto = Adto(line: line, starts: starts)
  }

  // MARK: - The app

  /// The app starts the SDK. No screen yet.
  func start(_ config: AdtoConfig = Harness.config, enabled: Bool = true) async {
    var config = config
    config.enabled = config.enabled && enabled
    adto.initialize(config)
    await settle()
  }

  /// A window of the app becomes active, as iOS reports it.
  func sceneActive() async {
    starts.sceneActive()
    await settle()
  }

  /// The app comes back to the screen.
  func becameActive() async {
    starts.becameActive()
    await settle()
  }

  /// Starts the SDK as an app does that the user opens.
  func open(enabled: Bool = true) async {
    await start(enabled: enabled)
    await sceneActive()
  }

  /// The process ends. Requests stay in `server.requests`.
  func close() async {
    process.close()
    await settle()
  }

  /// The app is closed and opened again: a new SDK, with what is on the disk.
  func relaunch() async {
    await close()
    server.forgetRequests()
    process = FakeProcess()
    line = AdtoLine(
      seams: process.seams(time: time, jobs: jobs, server: server, files: files, device: device, log: log),
      wiring: wiring)
    starts = FakeAppStarts()
    adto = Adto(line: line, starts: starts)
  }

  // MARK: - Time

  /// Runs the line and the jobs until nothing can go on.
  func settle() async {
    await jobs.settle()
  }

  func advance(_ ms: Int64) async {
    await time.advance(ms) { await settle() }
  }

  /// Lets time pass in steps of 100 ms until the condition is true, at most a
  /// minute.
  func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
    await settle()
    for _ in 0..<600 where !condition() { await advance(100) }
    if !condition() { XCTFail("this did not happen within a minute", file: file, line: line) }
  }

  // MARK: - Inside

  /// Reads or changes the state, as a command.
  func core<Value: Sendable>(_ command: @escaping @Sendable (Core) -> Value) async -> Value {
    await result(on: line) { command($0.core) }
  }

  /// Starts a call that may have to wait. It has reached the line's queue as
  /// soon as the test calls `settle`.
  func call<Value: Sendable>(_ work: @escaping @Sendable (Adto) async throws -> Value) -> Call<Value> {
    let call = Call<Value>()
    jobs.start { [adto] in
      do {
        call.answer.give(.success(try await work(adto)))
      } catch {
        call.answer.give(.failure(error))
      }
    }
    return call
  }

  struct Call<Value: Sendable>: Sendable {
    fileprivate let answer = Answer<Result<Value, any Error>>()
    var isDone: Bool { answer.isGiven }

    /// Fails after ten seconds: a call that has no answer after `settle` waits
    /// for something that the test did not give it.
    func value() async throws -> Value {
      guard let result = try await limited({ [answer] in await answer.value() }) else { throw CancellationError() }
      return try result.get()
    }
  }
}
