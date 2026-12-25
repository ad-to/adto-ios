import Foundation

@testable import AdtoSDK

/// The SDK's files in memory. They stay when the app is closed.
final class FakeDisk: StateFiles {
  struct Failure: Error {}

  enum Operation: Equatable, Sendable {
    case read(StateFile)
    case write(StateFile)
    case delete(StateFile)
  }

  private struct State {
    var files: [StateFile: Data] = [:]
    var unreadable: Set<StateFile> = []
    var unwritable: Set<StateFile> = []
    var undeletable: Set<StateFile> = []
    var failing: Set<Int> = []
    var actions: [Int: @Sendable () -> Void] = [:]
    var operations: [Operation] = []
  }

  private let state = Locked(State())

  /// What the SDK has done, in order, failures included.
  var operations: [Operation] { state.withLock { $0.operations } }
  func forgetOperations() { state.withLock { $0.operations = [] } }

  /// What is on the disk, whatever a switch below says.
  subscript(_ file: StateFile) -> String? {
    get { state.withLock { $0.files[file] }.map { String(decoding: $0, as: UTF8.self) } }
    set { state.withLock { $0.files[file] = newValue.map { Data($0.utf8) } } }
  }

  /// The same with bytes that are not text.
  func put(_ data: Data, in file: StateFile) { state.withLock { $0.files[file] = data } }
  func data(in file: StateFile) -> Data? { state.withLock { $0.files[file] } }

  /// The lines of the event queue.
  var events: [JsonObject] {
    (self[.eventQueue] ?? "").split(separator: "\n").compactMap { Json(String($0))?.object }
  }

  /// Reading it fails until this is called with false, or the SDK writes it.
  func failReads(of file: StateFile, _ fails: Bool = true) {
    state.withLock { if fails { $0.unreadable.insert(file) } else { $0.unreadable.remove(file) } }
  }

  /// Writing it fails and leaves the old file.
  func failWrites(of file: StateFile, _ fails: Bool = true) {
    state.withLock { if fails { $0.unwritable.insert(file) } else { $0.unwritable.remove(file) } }
  }

  func failDeletes(of file: StateFile, _ fails: Bool = true) {
    state.withLock { if fails { $0.undeletable.insert(file) } else { $0.undeletable.remove(file) } }
  }

  /// The operation with this number fails, counted from 1 since `operations`
  /// was last emptied.
  func fail(operation number: Int) {
    _ = state.withLock { $0.failing.insert(number) }
  }

  /// Runs `action` when the operation with this number is done, for example to
  /// close the app between two writes.
  func after(operation number: Int, _ action: @escaping @Sendable () -> Void) {
    state.withLock { $0.actions[number] = action }
  }

  func read(_ file: StateFile) throws -> Data? {
    try perform(.read(file)) { state in
      state.unreadable.contains(file) ? .failure(Failure()) : .success(state.files[file])
    }
  }

  func write(_ data: Data, to file: StateFile) throws {
    try perform(.write(file)) { state -> Result<Void, Failure> in
      if state.unwritable.contains(file) { return .failure(Failure()) }
      state.files[file] = data
      state.unreadable.remove(file)
      return .success(())
    }
  }

  func delete(_ file: StateFile) throws {
    try perform(.delete(file)) { state -> Result<Void, Failure> in
      if state.undeletable.contains(file) { return .failure(Failure()) }
      state.files[file] = nil
      state.unreadable.remove(file)
      return .success(())
    }
  }

  private func perform<Value>(
    _ operation: Operation, _ work: (inout State) -> Result<Value, Failure>
  ) throws -> Value {
    let (result, action) = state.withLock { state -> (Result<Value, Failure>, (@Sendable () -> Void)?) in
      state.operations.append(operation)
      let action = state.actions.removeValue(forKey: state.operations.count)
      if state.failing.remove(state.operations.count) != nil { return (.failure(Failure()), action) }
      return (work(&state), action)
    }
    action?()
    return try result.get()
  }
}
