import AdtoSDK
import Observation
import UIKit

/// Everything the app does with AdTo, and the list of what came back.
@MainActor @Observable
final class Sample {
  struct Entry: Identifiable {
    enum Kind { case call, link, install, error }

    let id = UUID()
    let time = Date()
    let kind: Kind
    let title: String
    let lines: [String]
  }

  let settings: Settings
  /// The newest first.
  private(set) var entries: [Entry] = []
  private(set) var isCollecting = false

  var customerID = "sample-customer"
  /// The last link that was made, or one that the user typed.
  var link = ""

  private let adto = Adto.shared

  init(settings: Settings) {
    self.settings = settings
  }

  var hasKey: Bool { !settings.key.isEmpty }

  func start() {
    guard hasKey else { return }
    adto.initialize(settings.config)
    // These loops run as long as the app, as this object does. A view uses `.task`, which ends with it.
    Task {
      // Links from handleUrl come here too, with inApp set. An app opens the screen here or with
      // handleUrl's answer, never with both.
      for await click in adto.linkClicks {
        add(.link, click.inApp ? "Link in the app" : "Link opened the app", Describe.click(click))
      }
    }
    Task {
      for await install in adto.installs { add(.install, "Install answer", Describe.install(install)) }
    }
    Task { isCollecting = await adto.isEnabled() }
  }

  // MARK: - Collection

  func setCollecting(_ isOn: Bool) {
    isCollecting = isOn
    run("Collection \(isOn ? "on" : "off")") {
      defer { Task { self.isCollecting = await self.adto.isEnabled() } }
      try await self.adto.setEnabled(isOn)
      return []
    }
  }

  // MARK: - Customer and events

  func identify() {
    adto.identify(customerId: customerID)
    add(.call, "identify", [customerID])
  }

  func logout() {
    run("logout") {
      await self.adto.logout()
      return []
    }
  }

  func trackEvent() {
    adto.trackEvent("sample_event", data: ["source": "sample app", "count": 1])
    add(.call, "trackEvent", ["sample_event"])
  }

  func trackConversion() {
    let id = "sample-\(UUID().uuidString)"
    adto.trackConversion(
      revenue: 4.99, currency: "EUR", eventName: "sample_purchase", productId: "sample_product", transactionId: id,
      store: .appStore, purchaseType: .oneTime)
    add(.call, "trackConversion", ["4.99 EUR", id])
  }

  func trackScreenView() {
    adto.trackScreenView("sample_screen", params: ["section": "events"])
    add(.call, "trackScreenView", ["sample_screen"])
  }

  func flush() {
    run("flush") {
      await self.adto.flush()
      return []
    }
  }

  // MARK: - Links

  func createLink() {
    run("createLink") {
      var request = AdtoLinkRequest(slug: "sample-\(UUID().uuidString.prefix(8).lowercased())")
      request.metadata = ["product": "camera", "price": 4.5, "tags": ["a", "b"]]
      request.iosDeepLinkPath = "products/42"
      request.androidDeepLinkPath = "products/42"
      request.campaign = "sample"
      let link = try await self.adto.createLink(request)
      self.link = link.url
      return Describe.link(link)
    }
  }

  func createReferralLink() {
    run("createReferralLink") {
      let link = try await self.adto.createReferralLink(customerId: self.customerID)
      self.link = link.url
      return Describe.link(link)
    }
  }

  func resolveLink() {
    run("resolveLink") {
      let host = ".adto.app"
      guard let url = URL(string: self.link), let from = url.host?.lowercased(), from.hasSuffix(host),
        let slug = url.pathComponents.dropFirst().first
      else { return ["Not https://<username>.adto.app/<slug>: \(self.link)"] }
      return Describe.resolution(
        try await self.adto.resolveLink(username: String(from.dropLast(host.count)), slug: slug))
    }
  }

  /// The link that started the app. `linkClicks` gives it too, so an app needs only one of them.
  func showInitialLink() {
    run("getInitialLink") {
      await self.adto.getInitialLink().map(Describe.click) ?? ["No link started the app"]
    }
  }

  /// A link that the user taps inside the app.
  func handleLink() {
    run("handleUrl") {
      guard let url = URL(string: self.link) else { return ["Not a link: \(self.link)"] }
      guard let click = await self.adto.handleUrl(url) else { return ["Not an AdTo link"] }
      // The whole link is in `linkClicks` too.
      return ["\(click.username)/\(click.slug)"]
    }
  }

  func copyLink() {
    UIPasteboard.general.string = link
    add(.call, "Copied", [link])
  }

  /// In the browser, as somebody without the app would open it.
  func openLinkInBrowser() {
    guard let url = URL(string: link) else { return }
    UIApplication.shared.open(url)
  }

  // MARK: - The install

  func showCurrentInstall() {
    run("currentInstall") {
      await self.adto.currentInstall.map(Describe.install) ?? ["No answer in this launch"]
    }
  }

  func showAttribution() {
    run("getAttributionData") {
      try await self.adto.getAttributionData().map(Describe.install) ?? [
        "No answer: collection is off, or the server knows no install"
      ]
    }
  }

  func showDiagnostics() {
    run("diagnostics") {
      let found = await self.adto.diagnostics()
      return found.isOK ? ["Nothing is wrong"] : found.startErrors.map { "Start: \($0)" } + found.warnings
    }
  }

  // MARK: - The list

  func clear() { entries = [] }

  /// For a message to somebody who looks into a problem.
  func copyList() {
    UIPasteboard.general.string = entries.map { entry in
      (["\(Describe.time(entry.time)) \(entry.title)"] + entry.lines).joined(separator: "\n")
    }.joined(separator: "\n\n")
  }

  private func run(_ title: String, _ call: @escaping @MainActor () async throws -> [String]) {
    Task {
      do {
        add(.call, title, try await call())
      } catch {
        add(.error, title, Describe.error(error))
      }
    }
  }

  private func add(_ kind: Entry.Kind, _ title: String, _ lines: [String]) {
    entries.insert(Entry(kind: kind, title: title, lines: lines), at: 0)
  }
}
