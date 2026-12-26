import AdtoSDK
import Foundation

/// The SDK's answers as lines of text. A value that is not there has no line.
enum Describe {
  static func click(_ click: AdtoLinkClick) -> [String] {
    let place = click.clickParams?.deepLink ?? click.linkResolution?.deepLinkPath
    return lines([
      ("leads to", place ?? "no place in the app"),
      ("link", "\(click.username)/\(click.slug)"),
      ("in the app", click.inApp ? "yes" : nil),
      ("url", click.originalUrl),
      ("received", time(click.receivedAt)),
      ("parameters", click.clickParams?.query.map { $0.map { "\($0)=\($1)" }.sorted().joined(separator: ", ") }),
    ]) + (click.linkResolution.map(resolution) ?? ["linkResolution: none"]) + (click.error.map(error) ?? [])
  }

  static func resolution(_ link: AdtoLinkResolution) -> [String] {
    lines([
      ("link id", link.id),
      ("url", link.url),
      ("type", link.type),
      ("deep link", link.deepLinkPath),
      ("target", link.target),
      ("clicks", link.clickCount.map(String.init)),
      ("data", link.metadata.map { text(.object($0)) }),
    ])
  }

  static func link(_ link: AdtoLink) -> [String] {
    lines([
      ("url", link.url),
      ("link id", link.id),
      ("app id", link.appId),
      ("deep link", link.iosDeepLinkPath),
      ("customer", link.referrerCustomerId),
      ("created via", link.createdVia),
      ("data", link.metadata.map { text(.object($0)) }),
    ])
  }

  static func install(_ install: AdtoInstall) -> [String] {
    lines([
      ("matched", install.matched ? "yes" : "no"),
      ("type", install.type),
      ("match source", install.matchSource),
      ("confidence", install.matchConfidence),
      ("install id", install.installId),
      ("link", install.slug.map { "\(install.username ?? "?")/\($0)" }),
      ("clicked", install.clickedAt.map(time)),
      ("invited by", install.link?.referrerCustomerId),
      ("deep link", install.deepLink),
      (
        "routing",
        install.routing.map { "\($0.slug ?? "?"), \($0.deepLink ?? "no place"), \($0.confidence ?? "?")" }
      ),
      ("data", install.customParameters.map { text(.object($0)) }),
      ("install state", install.installState),
      ("counted as", install.countedAs),
      ("reinstall", install.isReinstall ? "yes" : "no"),
      ("replayed", install.replayed ? "yes" : nil),
      ("claim", install.claim.map { "\($0) \(install.claimReason ?? "")" }),
      ("fraud flags", install.fraudFlags.isEmpty ? nil : install.fraudFlags.joined(separator: ", ")),
      ("last open", install.lastOpen.map { "\($0.username)/\($0.slug) at \(time($0.openedAt))" }),
    ])
  }

  static func error(_ error: any Error) -> [String] {
    guard let error = error as? AdtoError else { return [error.localizedDescription] }
    return [error.message]
      + lines([
        ("type", error.type.description),
        ("status", error.statusCode.map(String.init)),
        ("code", error.code),
        ("request id", error.requestId),
        ("details", error.details.isEmpty ? nil : text(.object(error.details))),
      ])
  }

  static func time(_ date: Date) -> String {
    date.formatted(.iso8601.time(includingFractionalSeconds: true))
  }

  private static func lines(_ values: [(String, String?)]) -> [String] {
    values.compactMap { name, value in value.map { "\(name): \($0)" } }
  }

  private static func text(_ value: AdtoValue) -> String {
    switch value {
    case .string(let value): "\"\(value)\""
    case .int(let value): "\(value)"
    case .double(let value): "\(value)"
    case .bool(let value): "\(value)"
    case .date(let value): time(value)
    case .array(let values): "[\(values.map(text).joined(separator: ", "))]"
    case .object(let values):
      "{\(values.sorted { $0.key < $1.key }.map { "\($0.key): \(text($0.value))" }.joined(separator: ", "))}"
    case .null: "null"
    }
  }
}
