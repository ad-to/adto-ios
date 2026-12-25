import CoreGraphics
import Foundation

struct Hardware: Equatable, Sendable {
  enum Kind: String, Sendable {
    case phone
    case tablet
  }

  /// Apple's name for the model, such as "iPhone16,1".
  var model: String?
  var manufacturer = "Apple"
  var kind: Kind
  /// Every iPhone and iPad with iOS 15 or later has this one.
  var cpu = "arm64"
  /// False on the simulator.
  var isPhysical: Bool
}

extension Hardware {
  /// - Parameter deviceName: `UIDevice.model`, such as "iPhone" or "iPad".
  init(model: String?, deviceName: String, isPhysical: Bool) {
    self.init(
      model: model, kind: deviceName.lowercased().contains("ipad") ? .tablet : .phone, isPhysical: isPhysical)
  }
}

struct Screen: Equatable, Sendable {
  var widthPx: Int
  var heightPx: Int
  /// Pixels per point.
  var density: Double
}

extension Screen {
  /// Nil for a size that is no screen, such as that of a window not yet laid out.
  init?(points: CGSize, scale: CGFloat) {
    let width = (points.width * scale).rounded()
    let height = (points.height * scale).rounded()
    guard scale > 0, let widthPx = Int(exactly: width), let heightPx = Int(exactly: height), widthPx > 0, heightPx > 0
    else { return nil }
    self.init(widthPx: widthPx, heightPx: heightPx, density: Double(scale))
  }
}

struct DisplaySettings: Equatable, Sendable {
  /// Of body text, in points. 17 unless the user changed it.
  var textSize: Int
  var isDark: Bool
  var isHighContrast: Bool
  var reducesMotion: Bool
}

/// A language in the form the server compares: language, script and region
/// with `_` between them, and today's codes instead of old ones. A web page
/// reports `he` for the phone that some systems still call `iw`.
enum PhoneLanguage {
  private static let languages = ["iw": "he", "in": "id", "ji": "yi", "jw": "jv", "mo": "ro"]
  private static let regions = ["BU": "MM", "DD": "DE", "FX": "FR", "TP": "TL", "YD": "YE", "ZR": "CD"]

  /// - Parameter tag: one of `Locale.preferredLanguages`, such as "zh-Hans-CN".
  static func text(_ tag: String) -> String? {
    var parts = tag.split(whereSeparator: { $0 == "-" || $0 == "_" })[...]
    guard let first = parts.popFirst()?.lowercased(), (2...8).contains(first.count), first.allSatisfy(isLetter)
    else { return nil }
    var text = languages[first] ?? first
    if let script = parts.first, script.count == 4, script.allSatisfy(isLetter) {
      text += "_" + script.prefix(1).uppercased() + script.dropFirst().lowercased()
      parts.removeFirst()
    }
    if let region = parts.first?.uppercased(),
      region.count == 2 && region.allSatisfy(isLetter) || region.count == 3 && region.allSatisfy(isDigit)
    {
      text += "_" + (regions[region] ?? region)
    }
    return text
  }

  private static func isLetter(_ character: Character) -> Bool { character.isASCII && character.isLetter }
  private static func isDigit(_ character: Character) -> Bool { character.isASCII && character.isNumber }
}
