/// Where the app's Info.plist lets Apple send the copies of its ad reports.
///
/// Only the word leaves the phone or reaches a log, never another address.
enum AdReportsEndpoint: String, Sendable {
  // The words are the server's.
  /// At least one key has the address of AdTo.
  case adto
  /// A key has an address, and none has that of AdTo.
  case other
  /// Neither key has one.
  case missing = "none"

  static let address = "https://adto.app"

  /// A blank text counts as missing.
  static func inApp(_ device: any DeviceAccess) -> AdReportsEndpoint {
    let found = AppleAdReports.endpointKeys.compactMap(device.infoText).filter { !$0.allSatisfy(\.isWhitespace) }
    if found.isEmpty { return .missing }
    return found.contains(where: isAdto) ? .adto : .other
  }

  /// Also with a slash at the end or capital letters. Nothing else may differ.
  private static func isAdto(_ text: String) -> Bool {
    [address, "\(address)/"].contains(text.lowercased())
  }

  /// What the developer can do so that AdTo gets the reports. Nil when it does.
  var hint: String? {
    switch self {
    case .adto: nil
    case .missing:
      "Apple's ad reports do not reach AdTo yet: your target's Info.plist does not name its address. "
        + "Paste these lines there, at the top level:\n\n\(Self.lines)\n\n"
        + "Then build the app again. If you don't want these reports, turn them off in the AdTo dashboard."
    case .other:
      "Apple's ad reports go to another tool: your target's Info.plist has another address than AdTo's. "
        + "To send them to AdTo, have these lines there instead, at the top level. "
        + "That stops that tool's reports:\n\n\(Self.lines)\n\n"
        + "Then build the app again. To keep the other tool, turn these reports off in the AdTo dashboard."
    }
  }

  private static let lines = AppleAdReports.endpointKeys
    .map { "<key>\($0)</key>\n<string>\(address)</string>" }.joined(separator: "\n")
}

extension Core {
  /// For the developer, when the account waits for Apple's reports and the app does not send them
  /// to AdTo. Nil without these settings, and when the account or the app does not want the reports.
  var adReportsHint: String? {
    guard let settings = serverSettings.current, settings.appleAdReports, config?.appleAdReportsSetting != false,
      let address = settings.appleAdReportsEndpoint, !address.allSatisfy(\.isWhitespace)
    else { return nil }
    return AdReportsEndpoint.inApp(seams.device).hint
  }
}
