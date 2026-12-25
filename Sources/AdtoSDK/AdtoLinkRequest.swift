/// A link to make with `createLink`. What stays nil is up to the app's settings.
public struct AdtoLinkRequest: Sendable, Equatable {
  /// The last part of the link. It must be free.
  public var slug: String
  /// The link's own web address. Nil: the app's.
  public var target: String?
  /// Your own data, which comes back with an install.
  public var metadata: [String: AdtoValue]?
  /// The app the link is for. Nil: this app, or the account's first one when AdTo does
  /// not know this one.
  public var appId: String?
  /// The place in the app, such as `products/42`.
  public var iosDeepLinkPath: String?
  public var androidDeepLinkPath: String?
  /// Where an iPhone without the app goes. Nil: the App Store.
  public var iosRedirectUrl: String?
  /// Where an Android phone without the app goes.
  public var androidRedirectUrl: String?
  /// Where a computer goes.
  public var fallbackUrl: String?
  /// The title of the preview in chats. Nil: the app's.
  public var ogTitle: String?
  public var ogDescription: String?
  public var ogImageUrl: String?
  /// Your own names for reports. The address of a tapped link can replace them.
  public var label: String?
  public var campaign: String?
  public var adgroup: String?
  public var creative: String?

  public init(slug: String) {
    self.slug = slug
  }
}
