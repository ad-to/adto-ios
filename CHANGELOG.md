# Changelog

All notable changes to adto-ios are listed here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **The advertising id (IDFA), for apps that want it.** It is a second product of this package, `AdtoAdId`,
  which you add to your target beside `AdtoSDK`. `AdtoAdId.requestTracking()` shows Apple's question,
  `AdtoAdId.trackingStatus()` gives the answer without asking, and `AdtoAdId.provider` reads the id for the new
  `AdtoConfig.advertisingIdProvider`. The README says [how to use it](README.md#advertising-id-idfa).
  - An app that does not add the product changes nothing: `AdtoSDK` reads no advertising id, links neither
    AdSupport nor AppTrackingTransparency, and sends what it sent before.
  - The id goes only with the registration of the install, and only when the user allowed tracking. So start
    with `enabled: false`, ask, and then call `setEnabled(true)`.
  - A `collect` list is exact here too: with one, add the new `.adId`.
  - **This can break your build:** a `switch` over `AdtoCollection` that names every case and has no `default`
    needs the new `.adId` and `.appleAdReports`.
  - **App Store privacy answers:** with the product, Device ID is linked to the user and used for tracking.
    The product has its own privacy manifest that says so.
- **Apple's ad reports start by themselves.** Apple sends copies of its ad reports (SKAdNetwork,
  AdAttributionKit) only after the app has set its conversion value once. When your `Info.plist` has
  `NSAdvertisingAttributionReportEndpoint` or `AttributionCopyEndpoint`, the SDK now sets it to 0 on the first
  launch of a new install, one time. The README says [how to use it](README.md#apples-ad-reports).
  - Without one of these keys no value is set. The SDK now links StoreKit, which is part of iOS, in every app.
  - A user who gets the SDK with a build more than an hour newer than the install sets nothing. An update within that
    hour, or one that was built before the user installed the app, can count as a new install. If that version also
    drops an SDK that set conversion values, the 0 can replace its value: keep `.appleAdReports` out of your `collect`
    list in that one version.
  - It happens at most 60 days after the install.
  - It stays silent next to another SDK that sets conversion values, such as Adjust's or Meta's. **Naming
    `.appleAdReports` in a `collect` list goes before that, and can replace the value of the other SDK.** Do it only
    when the SKAdNetwork part of that SDK is off.
  - It waits for a yes when collection starts off. It can't be taken back later.
  - To turn it off, use a `collect` list without the new `.appleAdReports`. A list that you already have is exact,
    so it stays off there until you add it.
  - **If your own code sets conversion values, turn it off.** The SDK can't see that, and its 0 could replace
    your value.
  - The registration of the install says how it went, in the new fields `apple_ad_reports` and
    `apple_ad_reports_error`.
  - For an account that has begun the setup in the dashboard, the SDK prints once in each launch which lines to paste
    into your target's `Info.plist`, or that another tool gets reports. It does so with `debugLogging` only.
    `diagnostics()` has the same text in its warnings.
  - The registration of the install also says whether these lines are there, in the new field
    `apple_ad_reports_endpoint`: `adto` (both lines), `partial` (one of the two), `other` or `none`. Another address is
    never sent.
  - `AdtoSDK` has a privacy manifest of its own now, next to the shared one. It says that the SDK reads one switch of
    Meta's SDK in your app's UserDefaults.

## [1.0.0-beta.2] - 2026-12-31

**Read this before you update: the Apple Ads token is now on by default.** While it is on, your App Store
privacy answers need **Advertising Data**. To keep it off, use the Apple Ads switch in the dashboard
(Integrations → Apple Ads) or a `collect` list without `.appleSearchAdsToken`. An app that already has a
`collect` list sees no change.

### Changed

- **The Apple Ads token is now on by default**, so the dashboard shows which Apple Ads campaign brought an
  install without a change in your code. The user sees no question, and the advertising id is still never
  read.
  - **To turn it off:** use the Apple Ads switch in the dashboard (Integrations → Apple Ads), or a
    `collect` list without `.appleSearchAdsToken`. The list is exact, as before: it goes before the switch,
    so an app that already has one sees no change.
  - **App Store privacy answers:** include Advertising Data (linked to the user, for analytics and developer
    advertising). The privacy manifest of the package now has it. The SDK itself uses none of it for tracking.
    If you connect an ad network in the dashboard, check your App Store answers for that too.
  - **On the first launch:** to prevent the SDK from reading or sending the token even then, set `collect`
    without `.appleSearchAdsToken`. The dashboard switch takes effect once the SDK receives the setting.
    Before then, the SDK may send a token, which the server discards when the switch is off.
  - By default only a new install sends the token. A phone that had the app before sends none, also when an
    update brings the SDK or this version. When a new install's token was not ready at the first launch, a
    later launch sends it.
  - On iOS 16.1 to 16.5 a read of the token resets SKAdNetwork conversion values that were set before it.
    There only the first try of a new install reads it, unless `collect` names it.

### Fixed

- **An Apple Ads token sent after the registration could be lost** when the answer named no install, such as
  that of a gateway on the way. The token is now sent again at the next launch.
- **The privacy manifest did not list all that the SDK sends.** New in it: Coarse Location (the place AdTo
  finds from the IP address; the SDK never asks for the location), Product Interaction, Other Diagnostic
  Data and Other Data Types. Your app's events (Other Usage Data) are now marked as linked to the user.
  Device ID and User ID now also name App Functionality. The SDK sends nothing new, but compare your App
  Store privacy answers with the list.

## [1.0.0-beta.1] - 2026-12-26

The first version. It was tried against the live AdTo server on simulators and on a real
iPhone with iOS 27, and not yet with an install from the App Store.

### Added

- The Swift package `AdtoSDK` for iOS 15 and later, with its privacy manifest and no
  dependencies.
- The public API: `Adto.shared` with all its calls and types.
- The choice about collection, saved on the phone and shared with the Flutter SDK. An opt-out also
  stops a request that is still waiting for its connection. An opt-out that could not be
  finished is tried again when the user comes back to the running app.
- The start: with the first screen the SDK reads the account's settings and sends the events that
  wait on the phone. It sends no event for a new install before the user sees the app.
- The registration of the install, with its answer in `installs` and `currentInstall`, and the daily
  sign that a phone is active. An install that the Flutter SDK registered is not registered again.
- The link that a user copied before the install and the Apple Ads token go with the registration, or
  after it when they come late. `installs` gives the new answer when that changes it.
- Links that open the app reach it, through `linkClicks`, `getInitialLink` and `handleUrl`: in
  order, once, and also with collection off. With collection on each one is reported, comes with
  `linkResolution`, and is named by the events after it.
- `createLink`, `createReferralLink` and `resolveLink`.
- Customers and events: `identify`, `logout`, `trackEvent`, `trackConversion`, `trackScreenView` and
  `flush`. Events wait on the phone until the server has them.
- `getAttributionData`: the server's answer about the install, from memory or asked for again.
- `diagnostics()`: what is wrong with the start, the key, the bundle ID, the URL scheme and the link
  domains. After another AdTo SDK in the same app this one does not start, and says so. The published
  Flutter and React Native SDKs are not recognised yet.
- Inside the package: signed requests, the correction of a wrong phone clock and the rules for link
  addresses.
