/// Compares the app with what the dashboard has about it, as far as the SDK knows
/// that. Made on the line.
struct Diagnostics: Sendable {
  /// How long the phone may take to tell the app's bundle ID. Without it that is not
  /// compared.
  static let appInfoWaitMs: Int64 = 1_500

  /// For the debug log, because `AdtoDiagnostics` only has what is wrong. It names
  /// nobody.
  let state: String

  private let isReleaseBuild: Bool
  private let isChoiceUnreadable: Bool
  /// What the app expects of its key.
  private let environment: AdtoEnvironment?
  private let settings: SdkSettings?
  /// The account's link domains that the SDK only knows from the server.
  private let unlistedDomains: [String]
  private let adReportsHint: String?

  init(_ core: Core, isReleaseBuild: Bool) {
    self.isReleaseBuild = isReleaseBuild
    isChoiceUnreadable = core.state.isUnreadable
    environment = core.config?.environment
    settings = core.serverSettings.current
    adReportsHint = core.adReportsHint
    let listed = UrlParser(
      baseUrl: core.config?.effectiveBaseUrl ?? AdtoConfig.defaultBaseUrl,
      rootDomain: core.config?.effectiveLinkRootDomain, ownDomains: core.config?.linkDomains ?? [], username: nil)
    unlistedDomains = (settings?.linkHosts ?? []).filter { host in
      UrlParts("https://\(host)/slug").flatMap(listed.name) == nil
    }
    state = [
      core.identity, "collection is \(Self.collection(core))",
      core.installID == nil ? "no registered install is known" : "the install is registered",
      settings == nil ? "no settings from the server" : "the settings are from the server",
    ].joined(separator: ", ")
  }

  private static func collection(_ core: Core) -> String {
    if core.state.isUnreadable { return "off, because the saved choice can't be read" }
    if let choice = core.state.choice { return choice ? "on" : "off, because the app called setEnabled(false)" }
    return core.isEnabled ? "on" : "off until the app calls setEnabled(true)"
  }

  /// Not `"\(environment)"`: an app can be built without the names of enum cases.
  private static func name(_ environment: AdtoEnvironment) -> String {
    environment == .test ? "test" : "live"
  }

  /// What is wrong, in words for the developer of the app.
  func warnings(bundleID: String?, urlSchemes: [String]) -> [String] {
    var warnings: [String] = []
    if isChoiceUnreadable {
      warnings.append("Collection is off: the saved choice could not be read.")
    }
    guard let settings else {
      warnings.append(
        "The app could not be compared with the dashboard: the SDK has no settings from the server yet. "
          + "It asks for them after the first screen, while collection is on.")
      return warnings
    }
    if let environment, environment != settings.environment {
      warnings.append(
        "This build expects a \(Self.name(environment)) key, but its key belongs to the "
          + "\(Self.name(settings.environment)) environment.")
    } else if environment == nil, isReleaseBuild, settings.environment == .test {
      warnings.append(
        "A release build with a test environment key: its installs and events stay out of your live numbers.")
    }
    if let bundleID, let expected = settings.iosBundleID, !expected.isEmpty, expected != bundleID {
      warnings.append("The dashboard has bundle ID \(expected), this build is \(bundleID).")
    }
    if let scheme = settings.iosAppScheme, !scheme.isEmpty,
      !urlSchemes.contains(where: { $0.lowercased() == scheme.lowercased() })
    {
      warnings.append("The URL scheme \"\(scheme)\" from the dashboard is not in Info.plist CFBundleURLTypes.")
    }
    if let adReportsHint { warnings.append(adReportsHint) }
    for domain in unlistedDomains {
      warnings.append(
        "The link domain \(domain) is not in AdtoConfig.linkDomains: its links can be dropped at the first launch, "
          + "until the SDK has the settings from the server.")
    }
    return warnings
  }
}
