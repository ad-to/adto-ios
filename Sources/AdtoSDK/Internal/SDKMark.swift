import Darwin

/// The mark that the first AdTo SDK of a process leaves for all others, which then do
/// not start. Two would write the same files, and each would register the install and
/// count for itself. An SDK that is built on this one is no other: it starts this one
/// under its own name.
protocol SDKMark: Sendable {
  /// Leaves `identity` when there is no mark yet.
  ///
  /// - Returns: the mark that is there now.
  func leave(_ identity: String) -> String
}

/// In the environment, which every part of an app can read whatever language it is
/// written in. It ends with the process.
struct EnvironmentMark: SDKMark {
  /// The same in all AdTo SDKs for iOS.
  static let name = "ADTO_SDK"

  func leave(_ identity: String) -> String {
    setenv(Self.name, identity, 0)
    return getenv(Self.name).map { String(cString: $0) } ?? identity
  }
}
