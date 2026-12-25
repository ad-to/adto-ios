/// What several reports say about the phone: the device id and the app. Each is
/// read when it is first needed and then kept for this process. Whoever asks
/// during a read gets its answer. Part of `Core`, so only the line touches it.
///
/// The jobs have no time limit of their own. See `Seams.within`.
final class DeviceValues {
  private struct Kept<Value: Sendable> {
    var value: Value?
    /// Who waits for the running read, by consent generation: an opt-out ends
    /// the read, and a yes after it needs a new one.
    var waiting: [Int: [Answer<Value>]] = [:]
  }

  private unowned let core: Core
  private var id = Kept<String>()
  private var app = Kept<AppInfo>()

  init(core: Core) {
    self.core = core
  }

  /// Nil when the app does not let the SDK collect it, and when the phone does
  /// not tell it.
  func deviceID(generation: Int) -> Job<String?> {
    guard let config = core.config, config.collectsDeviceTier else { return { nil } }
    let device = core.seams.device
    let isPersisted = config.persistDeviceId
    return get(\.id, generation) { await device.deviceID(persisted: isPersisted) }
  }

  func appInfo(generation: Int) -> Job<AppInfo?> {
    let device = core.seams.device
    return get(\.app, generation) { await device.appInfo() }
  }

  private func get<Value: Sendable>(
    _ place: ReferenceWritableKeyPath<DeviceValues, Kept<Value>> & Sendable, _ generation: Int,
    _ read: @escaping Job<Value?>
  ) -> Job<Value?> {
    if let value = self[keyPath: place].value { return { value } }
    let answer = Answer<Value>()
    let isRunning = self[keyPath: place].waiting[generation] != nil
    self[keyPath: place].waiting[generation, default: []].append(answer)
    if !isRunning {
      core.start { line in
        let value = await line.read(generation: generation, read)
        await line.run { $0.core.device.ended(place, generation, value) }
      }
    }
    return { await answer.value() }
  }

  private func ended<Value: Sendable>(
    _ place: ReferenceWritableKeyPath<DeviceValues, Kept<Value>> & Sendable, _ generation: Int, _ value: Value?
  ) {
    if let value { self[keyPath: place].value = value }
    for answer in self[keyPath: place].waiting.removeValue(forKey: generation) ?? [] { answer.give(value) }
  }
}
