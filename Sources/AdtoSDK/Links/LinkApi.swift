/// The app's own calls about links. The app asked for them itself, so they need no
/// consent and no screen. Errors go to the app and not to the log: the server's text
/// can quote what the app sent.
final class LinkApi: LinkApiSlot {
  /// How long a new link waits for the app's bundle id, and then goes without.
  static let readLimitMs: Int64 = 1_500
  /// The server refuses the whole link when it is longer.
  static let maxBundleIDLength = 255

  private unowned let core: Core

  init(_ core: Core) {
    self.core = core
  }

  func createLink(_ request: AdtoLinkRequest, _ reply: Reply<AdtoLink>) {
    let failure = "Failed to create link"
    answer(reply, failure: failure) { line throws(AdtoError) in
      guard let body = LinkBody.json(request, bundleID: await Self.bundleID(line)) else {
        throw .configuration("\(failure): its data is too large or nested too deep")
      }
      let call = ApiCall(method: .post, path: "/api/v1/links", body: { _ in body }, origin: .app)
      return try await ApiClient(line).model(call, accepts: [201], failure: failure) { AdtoLink($0) }
    }
  }

  func createReferralLink(customerID: String, campaign: String?, _ reply: Reply<AdtoLink>) {
    let failure = "Failed to create the referral link"
    answer(reply, failure: failure) { line throws(AdtoError) in
      let bundleID = await Self.bundleID(line)
      let body: JsonObject = [
        "customer_id": .string(customerID), "campaign": Json(campaign), "package_name": Json(bundleID),
        "platform": Json(bundleID.map { _ in "ios" }),
      ]
      let call = ApiCall(method: .post, path: "/api/v1/referral-links", body: { _ in body }, origin: .app)
      // 200: the customer had this link already.
      return try await ApiClient(line).model(call, accepts: [200, 201], failure: failure) { AdtoLink($0) }
    }
  }

  func resolveLink(username: String, slug: String, _ reply: Reply<AdtoLinkResolution>) {
    let failure = "Failed to resolve link"
    answer(reply, failure: failure) { line throws(AdtoError) in
      let call = ApiCall.resolve(LinkName(username: username, slug: slug), origin: .app)
      return try await ApiClient(line).model(call, failure: failure) { AdtoLinkResolution($0) }
    }
  }

  /// With it the server gives a new link to this app. Without it, an account with several
  /// apps gets the link for its oldest one. An `app_id` in the request wins. Nil when the
  /// phone does not tell it in time, or when it is longer than the server takes.
  ///
  /// Not from `DeviceValues`, whose reads end with a no: this call needs no consent.
  private static func bundleID(_ line: AdtoLine) async -> String? {
    let device = line.seams.device
    let bundleID = await line.seams.within(readLimitMs) { await device.appInfo()?.bundleID }
    return bundleID.flatMap { $0.utf16.count <= maxBundleIDLength ? $0 : nil }
  }

  /// Every way through `work` answers.
  private func answer<Value: Sendable>(
    _ reply: Reply<Value>, failure: String,
    _ work: @escaping @Sendable (AdtoLine) async throws(AdtoError) -> Value?
  ) {
    core.start { line in
      do throws(AdtoError) {
        guard let value = try await work(line) else { throw .unknown(failure) }
        reply.give(.success(value))
      } catch {
        reply.give(.failure(error))
      }
    }
  }
}

/// The request that makes a link.
struct LinkBody {
  /// The server takes no larger one.
  static let maxBytes = 1_024 * 1_024
  /// How many objects and lists can be around a value, the data itself included.
  static let maxDepth = 32

  private struct TooLarge: Error {}

  /// How long the text of the request so far is at least. A list that has another one many
  /// times in it is small in the memory of the app and endless as text, so the work has
  /// to end at the limit, not after it.
  private var bytes = 0

  /// - Parameter bundleID: that of the app that makes the link.
  /// - Returns: nil when it is too large. A link never loses a part of its data for that.
  static func json(_ request: AdtoLinkRequest, bundleID: String?) -> JsonObject? {
    guard let body = try? copy(request, bundleID: bundleID) else { return nil }
    return Json.object(body).data.count <= maxBytes ? body : nil
  }

  /// Throws as soon as the text would be too large for sure, before any is made.
  static func copy(_ request: AdtoLinkRequest, bundleID: String?) throws -> JsonObject {
    var body: JsonObject = [
      "slug": .string(request.slug),
      "target": Json(request.target),
      "app_id": Json(request.appId),
      "ios_deep_link_path": Json(request.iosDeepLinkPath),
      "android_deep_link_path": Json(request.androidDeepLinkPath),
      "ios_redirect_url": Json(request.iosRedirectUrl),
      "android_redirect_url": Json(request.androidRedirectUrl),
      "fallback_url": Json(request.fallbackUrl),
      "og_title": Json(request.ogTitle),
      "og_description": Json(request.ogDescription),
      "og_image_url": Json(request.ogImageUrl),
      "label": Json(request.label),
      "campaign": Json(request.campaign),
      "adgroup": Json(request.adgroup),
      "creative": Json(request.creative),
      "package_name": Json(bundleID),
      "platform": Json(bundleID.map { _ in "ios" }),
    ]
    var data = LinkBody()
    for (key, value) in body.pairs { try data.count(key.utf8.count + 3 + (value.string?.utf8.count ?? 0) + 2) }
    if let metadata = request.metadata { body["metadata"] = .object(try data.object(metadata, depth: 1)) }
    return body
  }

  private mutating func count(_ more: Int) throws {
    bytes += more
    if bytes > Self.maxBytes { throw TooLarge() }
  }

  /// - Parameter depth: how many objects and lists are around its values.
  private mutating func object(_ values: [String: AdtoValue], depth: Int) throws -> JsonObject {
    var pairs: [(key: String, value: Json)] = []
    for (key, value) in values {
      // With its quotes and the colon.
      try count(key.utf8.count + 3)
      // A number that JSON does not have is left out.
      if let value = try json(value, depth: depth) { pairs.append((key, value)) }
    }
    return JsonObject(pairs: pairs.sorted { $0.key < $1.key })
  }

  private mutating func json(_ value: AdtoValue, depth: Int) throws -> Json? {
    switch value {
    case .array(let values):
      guard depth < Self.maxDepth else { throw TooLarge() }
      return .array(
        try values.map { value in
          try count(1)
          return try json(value, depth: depth + 1) ?? .null
        })
    case .object(let values):
      guard depth < Self.maxDepth else { throw TooLarge() }
      try count(2)
      return .object(try object(values, depth: depth + 1))
    case .string(let text):
      try count(text.utf8.count + 2)
      return .string(text)
    case .date:
      // Always 24 characters and the quotes.
      try count(26)
      return Json(value)
    default:
      return Json(value)
    }
  }
}
