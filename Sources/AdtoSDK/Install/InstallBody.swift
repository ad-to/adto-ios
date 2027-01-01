import Foundation

/// What the phone tells for one try to register the install. Whatever can't be read,
/// or not in time, is nil: it never stops the registration.
struct InstallReads: Sendable {
  var dates: InstallDates?
  var app: AppInfo?
  var osVersion: String?
  var language: String?
  var signals = InstallSignals()
  /// Only with a provider of the app. No id when it is limited.
  var advertisingID: AdtoAdvertisingId?

  // Only with the device tier.
  var deviceID: String?
  var hardware: Hardware?
  var screen: Screen?
  var connection: ConnectionType?
  var display: DisplaySettings?
}

extension InstallReads {
  static let appInfoLimitMs: Int64 = 3_000
  /// For each other read.
  static let limitMs: Int64 = 1_500

  static func installDates(_ line: AdtoLine, generation: Int) async -> InstallDates? {
    let device = line.seams.device
    return await line.seams.within(limitMs) { await line.read(generation: generation) { await device.installDates() } }
  }

  /// All reads at the same time.
  ///
  /// - Parameter state: the install as this try began.
  static func all(
    _ line: AdtoLine, dates: InstallDates?, state: InstallState, generation: Int
  ) async -> InstallReads {
    let seams = line.seams
    let device = seams.device
    let (hasDeviceTier, adIDProvider, appInfo, id, signals, adReports) = await line.run { line in
      let core = line.core
      return (
        core.config?.collectsDeviceTier ?? false,
        core.config.flatMap { $0.collectsAdId ? $0.advertisingIdProvider : nil },
        core.device.appInfo(generation: generation),
        core.device.deviceID(generation: generation),
        core.slots.claims.signals(for: state, generation: generation),
        core.registrar?.appleAdReports.runningCall()
      )
    }
    @Sendable func read<Value: Sendable>(_ isWanted: Bool = true, _ read: @escaping Job<Value?>) async -> Value? {
      guard isWanted else { return nil }
      return await seams.within(limitMs) { await line.read(generation: generation, read) }
    }
    async let app = seams.within(appInfoLimitMs, appInfo)
    async let osVersion = read { await device.osVersion() }
    async let deviceID = seams.within(limitMs, id)
    async let hardware = read(hasDeviceTier) { await device.hardware() }
    async let screen = read(hasDeviceTier) { await device.screen() }
    async let connection = read(hasDeviceTier) { await device.connectionType() }
    async let display = read(hasDeviceTier) { await device.displaySettings() }
    // Its error can name anything, so it is not logged.
    async let advertisingID = read(adIDProvider != nil) { (try? await adIDProvider?())?.sendable }
    // They have their own time limit.
    async let found = line.read(generation: generation) { await signals() }
    async let adReportsEnd: Void? = seams.within(AppleAdReports.limitMs) {
      await line.read(generation: generation) { await adReports?() }
    }
    let reads = await InstallReads(
      dates: dates, app: app, osVersion: osVersion, language: device.language(), signals: found ?? InstallSignals(),
      advertisingID: advertisingID, deviceID: deviceID, hardware: hardware, screen: screen, connection: connection,
      display: display)
    // The request looks itself how the call ended.
    _ = await adReportsEnd
    return reads
  }
}

/// The request that registers the install.
enum InstallBody {
  /// iOS has no store referrer, and that is final.
  static let referrerStatus = "not_android"

  /// Made anew for each request: it says when it is sent.
  static func json(_ state: InstallState, _ reads: InstallReads, _ core: Core) -> JsonObject {
    let now = IsoTime.text(ms: core.seams.clock.wallMs())
    let offsetMin = core.seams.clock.utcOffsetMin()
    return [
      "app_platform": .string("ios_native"),
      "app_version": Json(reads.app?.version),
      "app_build_number": Json(reads.app?.buildNumber),
      "os": .string("ios"),
      "os_version": Json(reads.osVersion),
      "language": Json(reads.language),
      "timezone": .string(timezone(offsetMin: offsetMin)),
      "utc_offset_min": .int(Int64(offsetMin)),
      "metadata": .object([
        "sdk_version": .string(SDKVersion.current),
        "platform": .string("ios"),
        "is_mobile": .bool(true),
        "api_version": .string("v1"),
        "logged_via": .string("ios_native_sdk_auto"),
        "timestamp": .string(now),
      ]),
      "device_id": Json(reads.deviceID),
      "device_model": Json(reads.hardware?.model),
      "device_manufacturer": Json(reads.hardware?.manufacturer),
      "device_kind": Json(reads.hardware?.kind.rawValue),
      "cpu_type": Json(reads.hardware?.cpu),
      "screen_width": Json(reads.screen.map { String($0.widthPx) }),
      "screen_height": Json(reads.screen.map { String($0.heightPx) }),
      // Without a locale the decimal point is always a point.
      "screen_density": Json(reads.screen.map { String(format: "%.3f", $0.density) }),
      "connectivity_type": Json(reads.connection?.rawValue),
      "text_size": Json(reads.display.map { Int64($0.textSize) }),
      "dark_mode": Json(reads.display?.isDark),
      "high_contrast": Json(reads.display?.isHighContrast),
      "reduce_motion": Json(reads.display?.reducesMotion),
      "package_name": Json(reads.app?.bundleID),
      "is_physical_device": Json(reads.hardware?.isPhysical),
      "installer_package": Json(reads.app?.installer),
      "install_time": Json(reads.app?.installedMs),
      "update_time": Json(reads.app?.updatedMs),
      "clipboard_url": Json(reads.signals.pasteboardLink),
      "install_attempt_id": .string(state.attemptID),
      "recovered_from": Json(state.recoveredFrom),
      "attempt": .int(state.attempt),
      "previous_error": state.attempt > 1 ? Json(InstallFailure(saved: state.lastError)?.text) : nil,
      "created_at_client": .string(IsoTime.text(ms: state.createdAtMs)),
      "sent_at_client": .string(now),
      "referrer_status": .string(referrerStatus),
      "referrer_attempts": .int(0),
      "referrer_wait_ms": .int(0),
      // For the server an install that it lost is one that was there before.
      "install_state": Json(state.recoveredFrom != nil ? "reinstall" : reads.dates.flatMap(InstallClassifier.state)),
      "first_install_ts": Json(
        reads.dates?.firstInstallMs ?? reads.dates?.documentsCreatedMs ?? reads.app?.installedMs),
      "asa_token": Json(reads.signals.appleAdsToken),
      "apple_ad_reports": Json(core.registrar?.appleAdReports.outcome?.rawValue),
      "apple_ad_reports_error": Json(core.registrar?.appleAdReports.error),
      "apple_ad_reports_endpoint": .string(AdReportsEndpoint.inApp(core.seams.device).rawValue),
      "ad_id": Json(reads.advertisingID?.id),
      "ad_tracking_limited": Json(reads.advertisingID?.limited),
    ]
  }

  /// The offset as the Flutter SDK writes it, such as `-4:30:00.000000`.
  static func timezone(offsetMin: Int) -> String {
    let minutes = abs(offsetMin)
    return "\(offsetMin < 0 ? "-" : "")\(minutes / 60):\(minutes % 60 < 10 ? "0" : "")\(minutes % 60):00.000000"
  }
}
