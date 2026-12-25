/// Posts a command and waits for what it returns.
///
/// The command is posted, so it runs after everything that was posted before
/// it. It also runs when the caller is cancelled while it waits, or was
/// cancelled before: an opt-out must never get lost with the screen that
/// asked for it.
func result<Value: Sendable>(
  on line: AdtoLine, _ command: @escaping @Sendable (isolated AdtoLine) -> Value
) async -> Value {
  await withCheckedContinuation { caller in
    line.post { caller.resume(returning: command($0)) }
  }
}

/// Posts a command that answers later, for example after a request.
///
/// - Returns: nil as soon as the caller is cancelled. Only the waiting ends: the
///   command still runs, and so does the work it started.
func answer<Value: Sendable>(
  from line: AdtoLine, _ command: @escaping @Sendable (isolated AdtoLine, Answer<Value>) -> Void
) async -> Value? {
  let answer = Answer<Value>()
  line.post { command($0, answer) }
  return await withTaskCancellationHandler {
    await answer.value()
  } onCancel: {
    answer.give(nil)
  }
}

/// An answer that can also be an error for the app.
typealias Reply<Value> = Answer<Result<Value, AdtoError>>

/// The same for a call that can fail.
func reply<Value: Sendable>(
  from line: AdtoLine, _ command: @escaping @Sendable (isolated AdtoLine, Reply<Value>) -> Void
) async throws -> Value {
  guard let result = await answer(from: line, command) else { throw CancellationError() }
  return try result.get()
}
