/// What is set up wrongly, for developers.
public struct AdtoDiagnostics: Sendable, Equatable {
  /// Problems of `initialize`, such as an empty API key or a second call, or that it was
  /// not called yet.
  public let startErrors: [String]
  /// Where the app and the dashboard do not match.
  public let warnings: [String]

  /// Nothing was found.
  public var isOK: Bool { startErrors.isEmpty && warnings.isEmpty }

  init(startErrors: [String], warnings: [String]) {
    self.startErrors = startErrors
    self.warnings = warnings
  }
}
