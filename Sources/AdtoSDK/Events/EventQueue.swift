import Foundation

/// Events that wait to be sent, in memory and on the disk, the oldest first. So
/// they survive a launch without a connection. Part of `Core`, so only the line
/// touches it.
///
/// Until `start` events are only kept. Then a batch goes out when enough of them
/// wait, every half minute and at `flush`, one batch at a time. An event leaves
/// the queue when the server has it or will never take it. After a batch that has
/// to stay new events wait for the timer.
final class EventQueue {
  /// So many events don't wait for the timer.
  static let flushCount = 20
  static let flushIntervalMs: Int64 = 30_000
  static let batchSize = 100
  /// The oldest ones make room.
  static let maxEvents = 1_000
  static let maxEventBytes = 32 * 1_024
  /// The server takes no older ones.
  static let maxAgeMs: Int64 = 7 * 86_400_000

  private struct Queued {
    /// Tells which events a batch on its way has. Never given twice, so the answer
    /// to a batch from before a clear finds nothing.
    var id: Int
    /// The line in the file, never changed: another version of the SDK can have
    /// written it, with keys that this one doesn't know.
    var text: String
    /// By the phone's clock.
    var createdAtMs: Int64?
  }

  private enum Loading {
    case notYet
    case done
    /// The file is there and can't be read. It is left alone, and there is no queue
    /// until it can be read or was cleared.
    case unreadable
    /// It should be gone and is still there. Nobody reads it again.
    case notCleared
  }

  private unowned let core: Core
  private var events: [Queued] = []
  private var lastID = 0
  private var loading = Loading.notYet

  private(set) var isStarted = false
  private var timer: (any Cancellable)?
  /// Who waits for the batch on its way. Nil: there is none.
  private var waiting: [Answer<Void>]?
  /// The batch on its way is from before a stop. Another flush follows it.
  private var isFlushedAgain = false
  /// The last batch has to be sent again. New events do not start that before the timer,
  /// or each of them would.
  private var waitsForTimer = false

  init(core: Core) {
    self.core = core
  }

  var count: Int { events.count }
  /// Whether the last event given to `add` is kept: not one that is too large, and none
  /// while the file can't be read.
  private(set) var isKeeping = false

  // MARK: - Keeping

  /// Adds an event at the end and gives it an id, so the server counts it once
  /// however often it is sent.
  ///
  /// - Parameter unlessRepeated: leaves out an `identify` that says the same as
  ///   the last one in the queue.
  func add(_ event: JsonObject, unlessRepeated: Bool = false) {
    isKeeping = false
    var event = event
    if event["client_event_id"]?.string == nil { event["client_event_id"] = .string(UUID().uuidString.lowercased()) }
    let text = Json.object(event).text
    guard text.utf8.count <= Self.maxEventBytes else {
      return core.seams.log.debug("An event was dropped: it is larger than 32 KB")
    }
    guard isLoaded() else {
      return core.seams.log.debug("An event was dropped: the saved events can't be read")
    }
    isKeeping = true
    if unlessRepeated, repeatsLastIdentify(event) { return }
    append(text, event)
    events.removeFirst(max(0, events.count - Self.maxEvents))
    try? write()
    if events.count >= Self.flushCount, !waitsForTimer { flush() }
  }

  private func repeatsLastIdentify(_ event: JsonObject) -> Bool {
    let last = events.reversed().lazy.compactMap { Json($0.text)?.object }.first { $0["type"]?.string == "identify" }
    guard let last else { return false }
    return ["customer_id", "name", "email", "phone", "gender", "sign_in_method"].allSatisfy {
      last[$0]?.string == event[$0]?.string
    }
  }

  private func append(_ text: String, _ event: JsonObject) {
    lastID += 1
    let createdAtMs = event["client_timestamp"]?.string.flatMap { IsoTime.ms($0) }
    events.append(Queued(id: lastID, text: text, createdAtMs: createdAtMs))
  }

  /// Reads the file once. A line that is no event is left out: one that was
  /// written only in part must not stop the others.
  private func isLoaded() -> Bool {
    guard case .notYet = loading else { return loading == .done }
    guard let file = try? files.read(.eventQueue) ?? Data() else {
      loading = .unreadable
      core.seams.log.debug("The saved events can't be read. Until they can, new events are dropped")
      return false
    }
    loading = .done
    for line in file.split(whereSeparator: { $0 == UInt8(ascii: "\n") || $0 == UInt8(ascii: "\r") }) {
      let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: Self.space)
      if let event = Json(text)?.object { append(text, event) }
    }
    return true
  }

  /// The app came back to the screen. A file that could not be read before may be
  /// readable now.
  func readAgain() {
    guard loading == .unreadable else { return }
    loading = .notYet
    flush()
  }

  private static let space = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}"))

  /// Throws away everything, unread too. The answer to a batch on its way
  /// changes nothing any more.
  ///
  /// Throws when the file is still there. In memory they are gone all the same.
  func clear() throws {
    events = []
    // What is on the disk is not for this process, even when it stays there.
    loading = .notCleared
    try files.delete(.eventQueue)
    loading = .done
  }

  private var files: any StateFiles { core.seams.files }

  private func write() throws {
    try files.write(Data(events.map { $0.text + "\n" }.joined().utf8), to: .eventQueue)
  }

  // MARK: - Sending

  /// From now on events are sent, and what waits goes out now.
  func start() {
    if !isStarted {
      isStarted = true
      waitsForTimer = false
      // The batch on its way was stopped by the no before this. It sends
      // nothing, so a new one has to follow.
      isFlushedAgain = waiting != nil
      setTimer()
    }
    flush()
  }

  /// Events are only kept. A batch that waits for something does not go out: its
  /// permit is of the generation before.
  func stop() {
    isStarted = false
    isFlushedAgain = false
    timer?.cancel()
    timer = nil
  }

  private func setTimer() {
    timer = core.after(Self.flushIntervalMs) { line in
      line.core.queue.setTimer()
      line.core.queue.waitsForTimer = false
      line.core.queue.flush()
    }
  }

  /// Sends the oldest batch, or joins the one on its way.
  ///
  /// - Parameter done: answers when it has ended. At once when nothing is sent.
  func flush(_ done: Answer<Void>? = nil) {
    guard isStarted else {
      done?.give(())
      return
    }
    if waiting != nil {
      if let done { waiting?.append(done) }
      return
    }
    guard isLoaded(), case let batch = nextBatch(), !batch.isEmpty else {
      done?.give(())
      return
    }
    waiting = done.map { [$0] } ?? []
    let ids = Set(batch.map(\.id))
    let send = core.slots.telemetry.sendBatch(
      batch.compactMap { Json($0.text)?.object }, generation: core.generation)
    core.start { line in
      let outcome = await send()
      await line.run { $0.core.queue.ended(ids, outcome) }
    }
  }

  private func nextBatch() -> ArraySlice<Queued> {
    let oldestMs = core.seams.clock.wallMs() - Self.maxAgeMs
    let count = events.count
    events.removeAll { event in event.createdAtMs.map { $0 < oldestMs } ?? false }
    if events.count < count { try? write() }
    return events.prefix(Self.batchSize)
  }

  private func ended(_ ids: Set<Int>, _ outcome: BatchOutcome) {
    if outcome != .keep, events.contains(where: { ids.contains($0.id) }) {
      events.removeAll { ids.contains($0.id) }
      try? write()
    }
    // A batch from before a stop says nothing about the next one.
    waitsForTimer = outcome == .keep && !isFlushedAgain
    let callers = waiting ?? []
    waiting = nil
    if isFlushedAgain {
      isFlushedAgain = false
      flush()
      // They wait for that one too. There is none when nothing was left.
      if waiting != nil {
        waiting? += callers
        return
      }
    }
    for caller in callers { caller.give(()) }
  }
}
