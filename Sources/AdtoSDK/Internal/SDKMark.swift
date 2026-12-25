import Darwin

/// The mark that the first AdTo SDK of a process leaves for all others. An app must
/// have only one: they share their files, and each would register the install and
/// count for itself.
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

extension Core {
  /// Says so when another AdTo SDK started before this one. An SDK that is built on
  /// this one is no other: both have the same name.
  func markProcess() {
    let first = seams.mark.leave(identity)
    guard first != identity else { return }
    let problem = "Another AdTo SDK (\(first)) runs in this app too. Keep only one, or installs and events go wrong."
    seams.log.warn(problem)
    note(startError: problem)
  }
}
