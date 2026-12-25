import AdtoSDK
import Foundation

/// Every call an app can make, from the main actor, where most apps make them.
/// A plain `import`, so only what is public compiles here.
@MainActor
enum EveryCall {
  /// The names of the calls that threw, with what they said.
  static func run() async -> [String: String] {
    let adto = Adto.shared
    var errors: [String: String] = [:]
    func attempt(_ name: String, _ call: () async throws -> Void) async {
      do { try await call() } catch { errors[name] = error.localizedDescription }
    }

    let clicks = Task { for await click in adto.linkClicks { print(describe(click)) } }
    let installs = Task { for await install in adto.installs { print(describe(install)) } }
    defer {
      clicks.cancel()
      installs.cancel()
    }

    await attempt("setEnabled") { try await adto.setEnabled(false) }
    print(await adto.isEnabled())

    adto.identify(customerId: "customer-1")
    adto.identify(
      customerId: "customer-1", name: "A", email: "a@example.com", phone: "+100", gender: .female,
      signInMethod: .apple)
    adto.trackEvent("signup")
    adto.trackEvent(
      "signup", data: ["plan": "pro", "seats": 3, "price": .double(9.5), "tags": ["a", nil], "x": ["y": true]])
    adto.trackConversion(revenue: 9.99)
    adto.trackConversion(
      revenue: 9.99, currency: "USD", eventName: "renewal", productId: "pro", transactionId: "2",
      originalTransactionId: "1", store: .appStore, purchaseType: .subscription, quantity: 1, appStoreJWS: "jws",
      transactionType: .refund, metadata: ["screen": "paywall"])
    adto.trackScreenView("home")
    adto.trackScreenView("product", params: ["id": 42])
    await adto.flush()
    await adto.logout()

    let link = URL(string: "https://demo.testapp.invalid/spring")!
    adto.receive(link)
    if let click = await adto.getInitialLink() { print(describe(click)) }
    if let click = await adto.handleUrl(link) { print(describe(click)) }

    if let install = await adto.currentInstall { print(describe(install)) }
    await attempt("getAttributionData") { _ = try await adto.getAttributionData() }

    var request = AdtoLinkRequest(slug: "spring")
    request.metadata = ["season": "spring"]
    request.iosDeepLinkPath = "products/42"
    await attempt("createLink") { print(try await adto.createLink(request).url) }
    await attempt("createReferralLink") { print(try await adto.createReferralLink(customerId: "customer-1").url) }
    await attempt("createReferralLink with a campaign") {
      print(try await adto.createReferralLink(customerId: "customer-1", campaign: "spring").url)
    }
    await attempt("resolveLink") { print(try await adto.resolveLink(username: "demo", slug: "spring").url) }

    let diagnostics = await adto.diagnostics()
    print(diagnostics.isOK, diagnostics.startErrors, diagnostics.warnings)
    return errors
  }

  private static func describe(_ click: AdtoLinkClick) -> String {
    let place = click.linkResolution?.deepLinkPath ?? click.clickParams?.deepLink ?? "no place"
    return "\(click.username)/\(click.slug) at \(click.receivedAt): \(place), \(click.error?.message ?? "no error")"
  }

  private static func describe(_ install: AdtoInstall) -> String {
    "\(install.type): \(install.routing?.deepLink ?? install.deepLink ?? "no place"), \(install.link?.url ?? "no link")"
  }
}
