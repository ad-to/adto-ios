import Foundation

/// The streams the app reads, such as `linkClicks`. Behind a lock, because a
/// listener counts from the moment the app adds it, not from the moment the
/// line hears of it.
final class Listeners<Value: Sendable>: Sendable {
  typealias ID = Int

  private struct List {
    var lastID = 0
    var entries: [(id: ID, stream: AsyncStream<Value>.Continuation)] = []
  }

  private let list = Locked(List())

  /// A new listener. It ends when the app stops reading: its task is
  /// cancelled, or nothing holds the stream any more.
  func add() -> (id: ID, stream: AsyncStream<Value>) {
    let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .unbounded)
    let id = list.withLock { list in
      list.lastID += 1
      list.entries.append((list.lastID, continuation))
      return list.lastID
    }
    continuation.onTermination = { [weak self] _ in self?.remove(id) }
    return (id, stream)
  }

  private func remove(_ id: ID) {
    list.withLock { $0.entries.removeAll { $0.id == id } }
  }

  var isEmpty: Bool {
    list.withLock { $0.entries.isEmpty }
  }

  func contains(_ id: ID) -> Bool {
    list.withLock { $0.entries.contains { $0.id == id } }
  }

  /// To every listener.
  func send(_ value: Value) {
    for entry in list.withLock({ $0.entries }) { entry.stream.yield(value) }
  }

  /// To one listener.
  ///
  /// - Returns: false when it is gone.
  @discardableResult
  func send(_ value: Value, to id: ID) -> Bool {
    guard let entry = list.withLock({ $0.entries.first { $0.id == id } }) else { return false }
    if case .terminated = entry.stream.yield(value) { return false }
    return true
  }
}
