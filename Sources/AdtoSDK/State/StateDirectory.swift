import Foundation

/// The folder `adto` in the app's Application Support, left out of backups: a
/// backup restored on another phone must not say that the install was already
/// counted.
///
/// Folder and files can be read from the first unlock after a restart, also
/// while the phone is locked. That is the iOS default, set here because an app
/// can choose a stricter one, and a start in the background must still see the
/// consent choice.
final class StateDirectory: StateFiles {
  static let name = "adto"

  /// Nil when iOS does not name the parent folder. There is no other folder to
  /// use instead: a saved "no" would not be found there.
  let folder: URL?
  private let excludeFromBackup: @Sendable (String) -> Bool
  private let queue = DispatchQueue(label: "app.adto.sdk.state", qos: .userInitiated)

  init(parent: URL?, excludeFromBackup: @escaping @Sendable (String) -> Bool) {
    folder = parent?.appendingPathComponent(Self.name, isDirectory: true)
    self.excludeFromBackup = excludeFromBackup
  }

  func read(_ file: StateFile) async throws -> Data? {
    try await inOrder { [self] in
      do {
        return try Data(contentsOf: url(of: file))
      } catch CocoaError.fileReadNoSuchFile {
        return nil
      }
    }
  }

  func write(_ data: Data, to file: StateFile) async throws {
    try await inOrder { [self] in
      let target = try url(of: file)
      let temporary = temporaryURL(of: target)
      try prepareFolder()
      // Protection is given when a file is made, so don't reuse an old one.
      try removeIfThere(temporary)
      try data.write(to: temporary, options: .completeFileProtectionUntilFirstUserAuthentication)
      // On disk before it takes the place of the old file: a phone that turns
      // off now keeps the old one or the new one, never half of one.
      let handle = try FileHandle(forWritingTo: temporary)
      defer { try? handle.close() }
      try handle.synchronize()
      guard rename(temporary.path, target.path) == 0 else { throw POSIXError.last }
    }
  }

  func delete(_ file: StateFile) async throws {
    try await inOrder { [self] in
      let target = try url(of: file)
      // What an interrupted write left has the same content.
      try removeIfThere(temporaryURL(of: target))
      try removeIfThere(target)
    }
  }

  private func url(of file: StateFile) throws -> URL {
    guard let folder else { throw CocoaError(.fileNoSuchFile) }
    return folder.appendingPathComponent(file.rawValue)
  }

  /// The Flutter SDK's name for it too, so an old one is replaced.
  private func temporaryURL(of target: URL) -> URL {
    target.appendingPathExtension("tmp")
  }

  /// Before every write, so a folder that was deleted comes back.
  private func prepareFolder() throws {
    guard let folder else { throw CocoaError(.fileNoSuchFile) }
    let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
    // Best effort, as in the other SDKs: the state is worth more than the mark.
    try? FileManager.default.setAttributes(protection, ofItemAtPath: folder.path)
    _ = excludeFromBackup(folder.path)
  }

  private func removeIfThere(_ url: URL) throws {
    guard unlink(url.path) != 0, errno != ENOENT else { return }
    throw POSIXError.last
  }

  private func inOrder<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { waiter in
      queue.async { waiter.resume(with: Result(catching: work)) }
    }
  }
}

extension POSIXError {
  /// The error of the C call that just failed.
  fileprivate static var last: POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
