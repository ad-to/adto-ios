// What a job waits for besides requests. An opt-out ends these waits and lets
// the job go on, because it may have to write down how its work ended.

extension AdtoLine {
  /// For jobs: lets `ms` pass.
  ///
  /// - Returns: false when consent no longer allows the work. Then the time is
  ///   not over.
  nonisolated func sleep(_ ms: Int64, generation: Int) async -> Bool {
    let end = Answer<Bool>()
    let started = await run { line in
      line.core.addWait(generation) { end.give(false) }
        .map { (id: $0, timer: line.seams.scheduler.after(ms) { end.give(true) }) }
    }
    guard let started else { return false }
    let isOver = await end.value() ?? false
    started.timer.cancel()
    await run { $0.core.removeWait(started.id) }
    return isOver
  }

  /// For jobs: a read of the phone. An opt-out cancels it, so nothing is asked of
  /// the phone or written to the Keychain after a no. The wait then ends at once,
  /// also when the read itself goes on.
  ///
  /// Put it in `Seams.within` for a time limit.
  ///
  /// - Returns: nil also when consent no longer allows the work.
  nonisolated func read<Value: Sendable>(generation: Int, _ read: @escaping Job<Value?>) async -> Value? {
    let answer = Answer<Value>()
    let isOver = Answer<Void>()
    let id = await run { line in
      let id = line.core.addWait(generation) {
        answer.give(nil)
        isOver.give(())
      }
      if id != nil {
        line.core.start { _ in
          await withTaskGroup(of: Void.self) { group in
            group.addTask {
              // A no can come before the read has begun, and the cancelling after that.
              guard !isOver.isGiven else { return }
              answer.give(await read())
              isOver.give(())
            }
            await isOver.value()
            group.cancelAll()
          }
        }
      }
      return id
    }
    guard let id else { return nil }
    let value = await answer.value()
    await run { $0.core.removeWait(id) }
    return value
  }
}
