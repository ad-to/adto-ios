/// An AdTo link on its way to the app. Only the line touches it.
final class OpenedLink {
  var link: NamedLink
  /// What the app gets. Nil while the server is asked where the link leads.
  private(set) var click: AdtoLinkClick?
  private var waiting: [(AdtoLinkClick) -> Void] = []

  /// Somebody listened when `click` was there.
  fileprivate var hadListener = false

  init(_ link: NamedLink) {
    self.link = link
  }

  /// Runs `next` now, or as soon as `click` is there.
  func whenKnown(_ next: @escaping (AdtoLinkClick) -> Void) {
    if let click { next(click) } else { waiting.append(next) }
  }

  fileprivate func become(_ click: AdtoLinkClick) {
    self.click = click
    let waiting = waiting
    self.waiting = []
    for next in waiting { next(click) }
  }
}

/// Gives links to the app's listeners in the order in which they arrived, also
/// when a later one is looked up faster. Part of `LinkPipeline`, so only the line
/// touches it.
///
/// When nobody listens the newest link is held for the first listener: an app
/// often starts to listen only after its first screen is built.
final class LinkDelivery {
  static let holdMs: Int64 = 60_000

  private let listeners: Listeners<AdtoLinkClick>
  private let clock: any Clock
  /// Not delivered yet, in the order of their arrival.
  private var queue: [OpenedLink] = []
  /// The highest arrival number that the app got or that is held. Nothing older is
  /// held after it: it would take the user back to where they were before.
  private var newest = 0
  private var held: (number: Int, click: AdtoLinkClick, sinceMs: Int64)?

  init(listeners: Listeners<AdtoLinkClick>, clock: any Clock) {
    self.listeners = listeners
    self.clock = clock
  }

  /// Gives the link its place. The ones after it wait until it is `ready`.
  func add(_ link: OpenedLink) {
    queue.append(link)
  }

  func ready(_ link: OpenedLink, _ click: AdtoLinkClick) {
    link.hadListener = !listeners.isEmpty
    link.become(click)
    while let first = queue.first, let click = first.click {
      queue.removeFirst()
      deliver(first, click)
    }
  }

  private func deliver(_ link: OpenedLink, _ click: AdtoLinkClick) {
    let number = link.link.arrival.number
    if click.inApp {
      // The app has it from `handleUrl` already. So it is held for nobody, and a
      // listener that came later does not get it.
      if link.hadListener { listeners.send(click) }
    } else if !listeners.isEmpty {
      pass(number)
      listeners.send(click)
    } else if number > newest {
      pass(number)
      held = (number, click, clock.monoMs())
    }
  }

  /// The app got the link with this number.
  func pass(_ number: Int) {
    newest = max(newest, number)
    if let held, held.number < number { self.held = nil }
  }

  /// The app got this one as the launch link, so no later listener needs it.
  func read(_ number: Int) {
    pass(number)
    if held?.number == number { held = nil }
  }

  /// Gives the held link to a new listener. One that has left again does not take
  /// it along.
  func listenerAdded(_ id: Listeners<AdtoLinkClick>.ID) {
    guard let held else { return }
    let isOver = clock.monoMs() - held.sinceMs >= Self.holdMs
    if isOver || listeners.send(held.click, to: id) { self.held = nil }
  }
}
