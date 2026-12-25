/// The version of this SDK, and the only place that holds it. A test compares
/// it with the newest entry in CHANGELOG.md.
enum SDKVersion {
  static let current = "1.0.0-beta.1"

  /// How the SDK names itself to the server, unless an SDK on top of it does.
  static let identity = "adto-ios/\(current)"
}
