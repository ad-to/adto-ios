import Foundation

@testable import AdtoSDK

/// One run of the app. When it is closed its timers, its answers on the way and
/// its writes come to nothing, and the disk and the server stay.
final class FakeProcess: Sendable {
  private let alive = Locked(true)
  var isAlive: Bool { alive.withLock { $0 } }
  func close() { alive.withLock { $0 = false } }

  func seams(
    time: FakeTime, jobs: TestJobs, server: FakeServer, disk: FakeDisk, device: FakeDevice, log: FakeLog
  ) -> Seams {
    Seams(
      clock: time, scheduler: ProcessTimers(time: time, process: self), jobs: jobs,
      transport: FakeTransport(server: server, process: self), files: ProcessFiles(disk: disk, process: self),
      device: device, log: log)
  }
}

private struct ProcessTimers: Scheduler {
  let time: FakeTime
  let process: FakeProcess

  func after(_ delayMs: Int64, _ fire: @escaping @Sendable () -> Void) -> any Cancellable {
    time.after(delayMs) { [process] in
      if process.isAlive { fire() }
    }
  }
}

private struct ProcessFiles: StateFiles {
  let disk: FakeDisk
  let process: FakeProcess

  func read(_ file: StateFile) throws -> Data? {
    guard process.isAlive else { throw FakeDisk.Failure() }
    return try disk.read(file)
  }

  func write(_ data: Data, to file: StateFile) throws {
    guard process.isAlive else { throw FakeDisk.Failure() }
    try disk.write(data, to: file)
  }

  func delete(_ file: StateFile) throws {
    guard process.isAlive else { throw FakeDisk.Failure() }
    try disk.delete(file)
  }
}
