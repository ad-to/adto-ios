import CryptoKit
import Foundation

/// The app's settings in the dashboard, as the server sends them. What the app
/// itself sets in `AdtoConfig` goes before them.
struct SdkSettings: Sendable, Equatable {
  var appID = ""
  /// For Android.
  var fbAppID: String?
  /// For Android.
  var oemStoreReferrers = true
  /// The switch for the Apple Ads token. On also when the server does not say.
  var appleAdsToken = true
  /// The switch for the start of Apple's reports about ads. On also when the server does not say.
  var appleAdReports = true
  /// The address for these reports, once the account has begun to set them up. Only for a hint to
  /// the developer.
  var appleAdReportsEndpoint: String?
  /// Whether the pasteboard is read at the first launch. Nil: as usual, which on
  /// iOS is yes.
  var readClipboardOnInstall: Bool?
  var iosTapToStore = false
  var iosAppScheme: String?
  var androidAppScheme: String?
  var iosBundleID: String?
  var androidPackage: String?
  /// Where the account's links are: its own domain first, if it has one.
  var linkHosts: [String] = []
  /// The account of the key.
  var username: String?
  var environment = AdtoEnvironment.live
  /// How long they are good for.
  var cacheSeconds: Int64 = 3_600
}

extension SdkSettings {
  /// A value that is missing or of another type is the default.
  init(_ json: JsonObject) {
    let usual = SdkSettings()
    self.init(
      appID: json["app_id"]?.string ?? "",
      fbAppID: json["fb_app_id"]?.string,
      oemStoreReferrers: json["oem_store_referrers"]?.bool ?? usual.oemStoreReferrers,
      appleAdsToken: json["apple_ads_token"]?.bool ?? usual.appleAdsToken,
      appleAdReports: json["apple_ad_reports"]?.bool ?? usual.appleAdReports,
      appleAdReportsEndpoint: json["apple_ad_reports_endpoint"]?.string,
      readClipboardOnInstall: json["read_clipboard_on_install"]?.bool,
      iosTapToStore: json["ios_tap_to_store"]?.bool ?? usual.iosTapToStore,
      iosAppScheme: json["ios_app_scheme"]?.string,
      androidAppScheme: json["android_app_scheme"]?.string,
      iosBundleID: json["ios_bundle_id"]?.string,
      androidPackage: json["android_package"]?.string,
      linkHosts: json["link_hosts"]?.array?.compactMap(\.string) ?? [],
      username: json["username"]?.string,
      environment: json["environment"]?.string == "test" ? .test : .live,
      cacheSeconds: json["cache_seconds"]?.int ?? usual.cacheSeconds)
  }

  /// All of them, also those for Android, as the server sends them.
  var json: JsonObject {
    [
      "app_id": .string(appID),
      "fb_app_id": Json(fbAppID) ?? .null,
      "oem_store_referrers": .bool(oemStoreReferrers),
      "apple_ads_token": .bool(appleAdsToken),
      "apple_ad_reports": .bool(appleAdReports),
      "apple_ad_reports_endpoint": Json(appleAdReportsEndpoint) ?? .null,
      "read_clipboard_on_install": Json(readClipboardOnInstall) ?? .null,
      "ios_tap_to_store": .bool(iosTapToStore),
      "ios_app_scheme": Json(iosAppScheme) ?? .null,
      "android_app_scheme": Json(androidAppScheme) ?? .null,
      "ios_bundle_id": Json(iosBundleID) ?? .null,
      "android_package": Json(androidPackage) ?? .null,
      "link_hosts": .array(linkHosts.map(Json.string)),
      "username": Json(username) ?? .null,
      "environment": .string(environment == .test ? "test" : "live"),
      "cache_seconds": .int(cacheSeconds),
    ]
  }
}

/// The settings with the time they were fetched, in memory and on the disk. So
/// a launch without a connection uses the last ones.
struct SdkSettingsStore {
  private let files: any StateFiles
  /// Whose settings these are.
  private var owner = ""
  private(set) var settings: SdkSettings?
  private var fetchedAtMs: Int64?

  init(files: any StateFiles) {
    self.files = files
  }

  /// Settings belong to one key and one server. This names both in the file and
  /// tells nothing about the key.
  static func owner(of config: AdtoConfig) -> String {
    let text = "\(config.apiKey)\n\(config.effectiveBaseUrl)"
    return String(Signature.hex(SHA256.hash(data: Data(text.utf8))).prefix(16))
  }

  /// A file that can't be read is no file: the server has the settings. Nor is
  /// one of another owner, or of nobody.
  mutating func load(owner: String) {
    self.owner = owner
    guard let data = try? files.read(.serverSettings), let json = Json(data)?.object,
      json["owner"]?.string == owner
    else { return }
    settings = json["config"]?.object.map { SdkSettings($0) }
    fetchedAtMs = json["fetched_at"]?.string.flatMap { IsoTime.ms($0) }
  }

  /// A time in the future is from a clock that was wrong, and says nothing.
  func isFresh(nowMs: Int64) -> Bool {
    guard let settings, let fetchedAtMs, nowMs >= fetchedAtMs else { return false }
    return Double(nowMs - fetchedAtMs) < Double(settings.cacheSeconds) * 1_000
  }

  /// When they can't be written they are still good for this process.
  mutating func save(_ settings: SdkSettings, nowMs: Int64) {
    self.settings = settings
    fetchedAtMs = nowMs
    let file: JsonObject = [
      "fetched_at": .string(IsoTime.text(ms: nowMs)), "owner": .string(owner), "config": .object(settings.json),
    ]
    try? files.write(Json.object(file).data, to: .serverSettings)
  }
}
