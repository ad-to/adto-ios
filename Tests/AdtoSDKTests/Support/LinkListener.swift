import Foundation

@testable import AdtoSDK

/// A part of the app that reads `linkClicks`.
final class LinkListener: Sendable {
  private let list = Locked([AdtoLinkClick]())
  private let end = Answer<Void>()

  var clicks: [AdtoLinkClick] { list.withLock { $0 } }
  var slugs: [String] { clicks.map(\.slug) }

  /// Listens from now on. `settle` lets it read.
  init(_ h: Harness) {
    let stream = h.adto.linkClicks
    h.jobs.start { [list, end] in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { for await click in stream { list.withLock { $0.append(click) } } }
        await end.value()
        group.cancelAll()
      }
    }
  }

  /// The task that reads is cancelled.
  func stop() { end.give(()) }
}

extension Harness {
  static func link(_ slug: String) -> URL { URL(string: "https://demo.adto.app/\(slug)")! }

  /// Comes when everything is at rest, listens until it is again, and tells what
  /// came.
  func listen() async -> [String] {
    await settle()
    let listener = LinkListener(self)
    await settle()
    listener.stop()
    await settle()
    return listener.slugs
  }

  func receive(_ slug: String) async {
    adto.receive(Self.link(slug))
    await settle()
  }

  /// The scene connects as UIKit does it, with the link it was opened with or none.
  func connect(_ slug: String?) {
    let url = slug.map { Self.link($0).absoluteString }
    line.post { $0.core.sceneConnected(url) }
  }

  /// The user taps a link and the app starts.
  func open(link slug: String?, enabled: Bool = true) async {
    adto.initialize(enabled ? Self.config : Self.waiting)
    connect(slug)
    await sceneActive()
  }

  /// Nothing is sent before the app has asked the user.
  static let waiting: AdtoConfig = {
    var config = Harness.config
    config.enabled = false
    return config
  }()

  func initialLink() -> Call<AdtoLinkClick?> { call { await $0.getInitialLink() } }
  func handleUrl(_ slug: String) -> Call<AdtoLinkClick?> { call { await $0.handleUrl(Self.link(slug)) } }

  func holdDetails(of slug: String) -> Hold { server.holdAnswers(to: "/api/v1/resolve/demo/\(slug)") }

  /// The slugs that were reported to `path`, in order.
  func reported(_ path: String) -> [String] {
    server.requests(to: "/api/v1/\(path)").compactMap { $0.body?.object?["slug"]?.string }
  }
}
