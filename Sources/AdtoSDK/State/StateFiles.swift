import Foundation

/// The files the SDK keeps on the phone. Every AdTo SDK uses these names. A
/// renamed one would lose the state of existing users and count each of them
/// as a new install.
enum StateFile: String, CaseIterable, Sendable {
  case install = ".adto_install.json"
  /// The consent choice, the customer and the last link.
  case sdkState = ".adto_sdk_state.json"
  /// There when a logout could not be saved in `sdkState`.
  case logout = ".adto_logout.json"
  case serverSettings = ".adto_sdk_config.json"
  case eventQueue = ".adto_event_queue.jsonl"
}

/// Where the SDK keeps its files. Every call blocks its thread for the moment it
/// takes, and what it did is done when it returns. Only the line calls it, so
/// two calls never run side by side.
protocol StateFiles: Sendable {
  /// Nil only when there is no such file. Throws when it can't be read, for
  /// example before the first unlock: it may hold a "no" to collection.
  func read(_ file: StateFile) throws -> Data?

  /// Replaces the whole file, or leaves it as it was and throws.
  func write(_ data: Data, to file: StateFile) throws

  /// Fine when there is no such file. Throws when the file is still there.
  func delete(_ file: StateFile) throws
}
