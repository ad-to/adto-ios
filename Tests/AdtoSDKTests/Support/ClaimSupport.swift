import Foundation

@testable import AdtoSDK

/// What the tests of the late signals share.
enum Claims {
  static let link = "https://demo.adto.app/spring?adto_click=abcdefgh1234"
  static let token = "apple-ads-token"
  /// The id in the server's sample answer to an install.
  static let id = "00000002-0000-4000-8000-000000000000"
  /// For every install.
  static let anyPath = "/api/v1/app-installs/*/claim"
  static func path(_ id: String) -> String { "/api/v1/app-installs/\(id)/claim" }

  static let withToken: AdtoConfig = {
    var config = Harness.config
    config.collect = [.deviceTier, .pasteboard, .appleSearchAdsToken]
    return config
  }()

  /// The server's answer to an install or a claim.
  static func answer(_ fields: JsonObject = [:], id: String = id) -> FakeServer.Reply {
    var json: JsonObject = ["matched": .bool(false), "type": .string("organic"), "install_id": .string(id)]
    for (key, value) in fields.pairs { json[key] = value }
    return .json(Json.object(json).text)
  }

  static let credited = answer(["matched": .bool(true), "match_source": .string("clipboard")])
  static let upgraded = answer([
    "matched": .bool(true), "match_source": .string("clipboard"), "claim": .string("upgraded"),
  ])
  static let unchanged = answer(["claim": .string("unchanged")])

  static let linkClaim: [String: Json] = ["claim_source": .string("clipboard"), "clipboard_url": .string(link)]
  static let tokenClaim: [String: Json] = ["claim_source": .string("late_referrer"), "asa_token": .string(token)]
}

extension FakeServer {
  /// All claims, whatever install they name.
  var claims: [Request] { requests.filter { $0.path.hasSuffix("/claim") } }
  var claimBodies: [[String: Json]] {
    claims.map { Dictionary($0.body?.object?.pairs.map { ($0.key, $0.value) } ?? []) { _, last in last } }
  }
}

extension FakeDevice {
  func count(of read: Read) -> Int { reads.filter { $0 == read }.count }
}

extension Harness {
  /// An app that starts with everything on it: a link on the pasteboard, and the
  /// account's settings from before.
  static func withALink(_ link: String? = Claims.link, _ wiring: Wiring = .installAndStandIns) -> Harness {
    let h = Harness(wiring: wiring)
    h.saveSettings()
    h.device.values.pasteboardLink = link
    return h
  }

  func open(_ config: AdtoConfig) async {
    await start(config)
    await sceneActive()
  }
}
