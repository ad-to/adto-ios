import Foundation

@testable import AdtoSDK

extension Harness {
  /// The events that the server got since the last `forgetRequests`, in order.
  var sentEvents: [JsonObject] {
    server.requests(to: "/api/v1/events").flatMap {
      $0.body?.object?["events"]?.array?.compactMap(\.object) ?? []
    }
  }

  var sentIdentifies: [JsonObject] { sentEvents.filter { $0["type"] == .string("identify") } }

  /// The app sends what is queued and does not wait for it.
  func flush() async {
    _ = call { await $0.flush() }
    await settle()
  }

  func saved(_ key: String) -> Json? { disk[.sdkState].flatMap { Json($0)?.object?[key] } }
}

/// The values of these keys, a dash for one that is not there.
func fields(_ events: [JsonObject], _ keys: String...) -> [String] {
  events.map { event in keys.map { event[$0].map { $0.string ?? $0.text } ?? "-" }.joined(separator: " ") }
}

/// A disk that keeps nothing more after some changes, as when the process ends
/// there.
final class CutDisk: StateFiles {
  let disk = FakeDisk()
  private let left = Locked(Int?.none)

  /// The process can go on in the test, but only so many changes stay. Nil: all.
  func keep(_ changes: Int?) { left.withLock { $0 = changes } }

  private func isKept() -> Bool {
    left.withLock { left in
      guard let count = left else { return true }
      left = max(0, count - 1)
      return count > 0
    }
  }

  func read(_ file: StateFile) throws -> Data? { try disk.read(file) }
  func write(_ data: Data, to file: StateFile) throws { if isKept() { try disk.write(data, to: file) } }
  func delete(_ file: StateFile) throws { if isKept() { try disk.delete(file) } }
}
