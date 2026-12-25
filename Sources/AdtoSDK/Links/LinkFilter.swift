/// Addresses that bring a user back from a sign-in. They can hold a password in
/// all but name, so the SDK never reports them, passes them on or logs them.
enum LinkFilter {
  private static let tokens: Set<String> = ["access_token", "id_token", "oauth_token"]

  static func isSensitive(_ url: UrlParts) -> Bool {
    if url.scheme != "http", url.scheme != "https", isSignIn(scheme: url.scheme) { return true }
    if url.queryPairs.contains(where: { tokens.contains($0.key.lowercased()) }) { return true }
    // Some services put it after the `#`.
    return url.fragment.split(whereSeparator: { $0 == "&" || $0 == "?" }).contains { pair in
      tokens.contains { pair.hasPrefix("\($0)=") }
    }
  }

  /// Facebook, LinkedIn, Pinterest, Twitter and Google, and everyone's "oauth".
  private static func isSignIn(scheme: String) -> Bool {
    if ["fb", "li", "pdk"].contains(where: { isNumber(after: $0, in: scheme) }) { return true }
    if scheme.hasPrefix("twitterkit-") || scheme.contains("oauth") { return true }
    let google = "com.googleusercontent.apps."
    guard scheme.hasPrefix(google) else { return false }
    let rest = scheme.dropFirst(google.count)
    guard let dash = rest.firstIndex(of: "-") else { return false }
    return isNumber(rest[..<dash])
  }

  private static func isNumber(after prefix: String, in scheme: String) -> Bool {
    scheme.hasPrefix(prefix) && isNumber(scheme.dropFirst(prefix.count))
  }

  private static func isNumber(_ text: Substring) -> Bool {
    !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber }
  }
}
