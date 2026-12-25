import Foundation

/// The one ordered queue of work in the SDK, and the owner of its state.
///
/// - Every call of the app, link, timer and report of iOS is a command. Commands
///   run one at a time, in the order in which they were posted.
/// - A command never waits: its type has no `async`. It may read and write the
///   SDK's small files. What waits is a job (`Core.start`), which comes back
///   with `run`.
/// - Nothing in this file waits either, apart from the one reader of the inbox.
///   An actor lets other work in at every `await`, and then a command would no
///   longer be one step.
actor AdtoLine {
  typealias Command = @Sendable (isolated AdtoLine) -> Void

  nonisolated let seams: Seams
  /// The listeners are the only state outside the line: a listener counts from
  /// the moment the app adds it.
  nonisolated let linkListeners = Listeners<AdtoLinkClick>()
  nonisolated let installListeners = Listeners<AdtoInstall>()

  private nonisolated let inbox: AsyncStream<Command>.Continuation
  private let wiring: Wiring
  private(set) lazy var core = Core(line: self, wiring: wiring)

  init(seams: Seams, wiring: Wiring = .complete) {
    self.seams = seams
    self.wiring = wiring
    // One stream with one reader. A task per command would let commands
    // overtake each other: Swift does not start tasks in order.
    let (stream, continuation) = AsyncStream<Command>.makeStream(bufferingPolicy: .unbounded)
    inbox = continuation
    seams.jobs.start { [weak self] in
      for await command in stream {
        guard let self else { return }
        await self.perform(command)
      }
    }
  }

  deinit {
    inbox.finish()
  }

  /// Puts a command at the end of the queue. From any thread; never blocks.
  nonisolated func post(_ command: @escaping Command) {
    inbox.yield(command)
  }

  private func perform(_ command: Command) {
    command(self)
  }

  /// For jobs: one step on the line, with its result. It has no fixed place
  /// among the commands in the queue, just as the answer of a server has none.
  func run<Value: Sendable>(_ block: @Sendable (isolated AdtoLine) throws -> Value) rethrows -> Value {
    try block(self)
  }
}
