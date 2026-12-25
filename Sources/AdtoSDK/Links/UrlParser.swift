import Foundation

/// Which link of which account an address names.
struct LinkName: Sendable, Equatable {
  /// Empty for the account's own domain while the SDK does not know the account.
  var username: String
  var slug: String
}

/// Tells AdTo links from all other addresses. The forms:
///
/// - `https://<username>.<root>/<slug>`
/// - `https://<API host>/r/<username>/<slug>`
/// - `https://<the account's own domain>/<slug>`, or `/r/<username>/<slug>` there
/// - `<scheme>://…?adto_l=<username>/<slug>`: with an app's own scheme only
///   `adto_l` names the link. The rest is a place in the app, so that
///   `myapp://products/42` is not taken for one.
/// - For development: `http://localhost:3000?user=<username>/<slug>` and
///   `adto://<username>/<slug>`
struct UrlParser: Sendable {
  private let apiHost: String
  private let root: String
  private let ownDomains: Set<String>
  private let username: String

  /// - Parameters:
  ///   - rootDomain: the domain under which every account has its links. Nil:
  ///     the host of `baseUrl`.
  ///   - ownDomains: the account's own link domains. The API's host and what is
  ///     under the root are none, whatever the list says.
  ///   - username: the account of the key, when the SDK knows it.
  init(baseUrl: String, rootDomain: String?, ownDomains: [String], username: String?) {
    let apiHost = UrlParts(baseUrl)?.host ?? ""
    let root = rootDomain.flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? apiHost
    self.apiHost = apiHost
    self.root = root
    self.username = username ?? ""
    self.ownDomains = Set(
      ownDomains.map(Self.domain).filter { !$0.isEmpty && $0 != apiHost && !$0.hasSuffix(".\(root)") })
  }

  private static func domain(_ text: String) -> String {
    var domain = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    while domain.last == "." { domain.removeLast() }
    return domain
  }

  /// Nil when it is not an AdTo link.
  func name(_ url: UrlParts) -> LinkName? {
    guard let name = find(url), !name.slug.isEmpty else { return nil }
    return name
  }

  private func find(_ url: UrlParts) -> LinkName? {
    let host = url.host
    let path = url.pathSegments

    if host.contains("localhost"), let user = url.query("user") {
      let parts = user.split(separator: "/", omittingEmptySubsequences: false)
      return parts.count == 2 ? LinkName(username: String(parts[0]), slug: String(parts[1])) : nil
    }
    guard url.scheme == "http" || url.scheme == "https" else {
      if let tag = url.query("adto_l") { return Self.tagged(tag) }
      if url.scheme == "adto", !host.isEmpty, let slug = path.first { return LinkName(username: host, slug: slug) }
      return nil
    }

    let explicit = path.count >= 3 && path[0] == "r" ? LinkName(username: path[1], slug: path[2]) : nil
    if ownDomains.contains(host) {
      return explicit ?? path.first.map { LinkName(username: username, slug: $0) }
    }
    if host != apiHost, host.hasSuffix(".\(root)") {
      let username = String(host.dropLast(root.count + 1))
      guard !username.isEmpty, !username.contains("."), let slug = path.first else { return nil }
      return LinkName(username: username, slug: slug)
    }
    return host == apiHost ? explicit : nil
  }

  /// `<username>/<slug>` with the letters the server uses in them.
  private static func tagged(_ tag: String) -> LinkName? {
    let parts = tag.trimmingCharacters(in: .whitespacesAndNewlines).split(
      separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, let first = parts[0].unicodeScalars.first, isAlphanumeric(first),
      parts[0].unicodeScalars.allSatisfy({ isAlphanumeric($0) || "._-".unicodeScalars.contains($0) }),
      (1...128).contains(parts[1].unicodeScalars.count),
      parts[1].unicodeScalars.allSatisfy({ isAlphanumeric($0) || "_-".unicodeScalars.contains($0) })
    else { return nil }
    return LinkName(username: String(parts[0]), slug: String(parts[1]))
  }

  private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar {
    case "a"..."z", "A"..."Z", "0"..."9": true
    default: false
    }
  }
}

extension Core {
  /// Knows the domains that the app listed and those the server named.
  var urlParser: UrlParser {
    UrlParser(
      baseUrl: config?.effectiveBaseUrl ?? AdtoConfig.defaultBaseUrl, rootDomain: config?.effectiveLinkRootDomain,
      ownDomains: (config?.linkDomains ?? []) + (serverSettings.current?.linkHosts ?? []),
      username: serverSettings.current?.username)
  }
}
