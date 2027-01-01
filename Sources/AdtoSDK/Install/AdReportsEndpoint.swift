import Foundation

/// Where the app's Info.plist lets Apple send the copies of its ad reports.
///
/// Only the word leaves the phone or reaches a log, never another address.
enum AdReportsEndpoint: String, Sendable {
  // The words are the server's.
  /// Both keys have the address of AdTo.
  case adto
  /// One key has it. The other one is missing or has another address.
  case partial
  /// A key has an address, and none has that of AdTo.
  case other
  /// Neither key has one.
  case missing = "none"

  static func inApp(_ device: any DeviceAccess) -> AdReportsEndpoint {
    let keys = AppleAdReports.endpointKeys.map { Key($0, device) }
    if keys.allSatisfy({ $0.value == .adto }) { return .adto }
    if keys.contains(where: { $0.value == .adto }) { return .partial }
    return keys.contains { $0.value == .other } ? .other : .missing
  }

  /// What the developer can do so that AdTo gets the reports. Nil when it gets all of them.
  static func hint(_ device: any DeviceAccess) -> String? {
    let keys = AppleAdReports.endpointKeys.map { Key($0, device) }
    switch inApp(device) {
    case .adto: return nil
    case .partial:
      let rest = keys.filter { $0.value != .adto }
      if rest.contains(where: { $0.value == .missing }) {
        return "Apple's ad reports reach AdTo only in part: one of the two lines is not in your target's Info.plist. "
          + "Paste it there, at the top level:\n\n\(lines(rest))\n\n"
          + "Then build the app again. If you don't want these reports, turn them off in the AdTo dashboard."
      }
      return "Apple's ad reports reach AdTo only in part: your target's Info.plist has another address under "
        + "\(rest.map(\.name).joined()), so another tool gets these reports. To send them to AdTo, have this line "
        + "there instead. That stops that tool's reports:\n\n\(lines(rest))\n\n"
        + "Then build the app again. To keep the other tool, leave its address there. This hint ends when you turn "
        + "the reports off in the AdTo dashboard."
    case .other:
      return "Apple's ad reports go to another tool: your target's Info.plist has another address than AdTo's. "
        + "To send them to AdTo, have these lines there instead, at the top level. "
        + "That stops that tool's reports:\n\n\(lines(keys))\n\n"
        + "Then build the app again. To keep the other tool, turn these reports off in the AdTo dashboard."
    case .missing:
      return "Apple's ad reports do not reach AdTo yet: your target's Info.plist does not name its address. "
        + "Paste these lines there, at the top level:\n\n\(lines(keys))\n\n"
        + "Then build the app again. If you don't want these reports, turn them off in the AdTo dashboard."
    }
  }

  private static func lines(_ keys: [Key]) -> String {
    keys.map { "<key>\($0.name)</key>\n<string>https://adto.app</string>" }.joined(separator: "\n")
  }

  /// One of Apple's two keys, and whose address it has.
  private struct Key {
    enum Value { case adto, other, missing }
    var name: String
    var value: Value

    init(_ name: String, _ device: any DeviceAccess) {
      self.name = name
      if let text = device.infoText(name) {
        // A blank one counts as missing.
        value = text.allSatisfy(\.isWhitespace) ? .missing : Self.isAdto(text) ? .adto : .other
      } else {
        // A number or a list is no address of AdTo.
        value = device.hasInfo(name) ? .other : .missing
      }
    }

    /// Apple uses only the domain of the address. So AdTo's is every https address on adto.app or a
    /// host below it, whatever else is in it.
    private static func isAdto(_ text: String) -> Bool {
      let address = #"^\s*https://([a-z0-9_-]+\.)*adto\.app(:\d+)?([/?#].*)?\s*$"#
      return text.range(of: address, options: [.regularExpression, .caseInsensitive]) != nil
    }
  }
}

extension Core {
  /// For the developer, when the account waits for Apple's reports and the app does not send them
  /// to AdTo. Nil without these settings, and when the account does not want the reports.
  var adReportsHint: String? {
    guard let settings = serverSettings.current, settings.appleAdReports,
      let address = settings.appleAdReportsEndpoint, !address.allSatisfy(\.isWhitespace)
    else { return nil }
    return AdReportsEndpoint.hint(seams.device)
  }
}
