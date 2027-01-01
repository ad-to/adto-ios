<p align="center">
  <a href="https://adto.app/?utm_source=adto-ios&amp;utm_medium=readme"><img src=".github/adto-readme.png" alt="AdTo: iOS SDK" width="800"></a>
</p>

# AdTo for iOS

With [AdTo](https://adto.app/?utm_source=adto-ios&utm_medium=readme) you make links to your app. This SDK opens them on the right screen, also when
the user has to install the app first. It tells you which link brought each install, and it reports sign-ups,
purchases and other events.

> [!IMPORTANT]
> **This is a beta.** The SDK was tried against the live AdTo server on simulators and on a real iPhone with iOS 27, but
> on no iOS before 26, and not yet with an install from the App Store. The API can still change. For Flutter and React
> Native apps use [flutter_adto](https://github.com/ad-to/flutter_adto) and
> [react-native-adto](https://github.com/ad-to/react-native-adto).

[Install](#install) • [Setup](#setup) • [Open links](#open-links) • [Install attribution](#install-attribution) • [Events](#customers-and-events) • [Consent](#consent) • [Create links](#create-links) • [Testing](#test-your-setup) • [Common problems](#common-problems)

## Requirements

- iOS 15 or later, and Xcode 26 or later.
- The app itself. The SDK does not run in app extensions.
- One AdTo SDK per app. Do not add this one to an app that has `flutter_adto` or `react-native-adto`.

An app that moves from our Flutter SDK to this one keeps its install.

## Install

In Xcode, choose **File → Add Package Dependencies…** and paste `https://github.com/ad-to/adto-ios`. Set
**Dependency Rule** to **Exact Version** and enter `1.0.0-beta.2`. Then add the product **AdtoSDK** to your app's target.
From the next version on there is a second product, **AdtoAdId**: leave it out, unless you want the
[advertising ID](#advertising-id-idfa).

Or in a `Package.swift`:

```swift
dependencies: [
  .package(url: "https://github.com/ad-to/adto-ios", exact: "1.0.0-beta.2")
],
targets: [
  .target(name: "MyApp", dependencies: [.product(name: "AdtoSDK", package: "adto-ios")])
]
```

While the SDK is a beta, Xcode does not find a new version by itself: change the version when you want a newer one. The
[changelog](CHANGELOG.md) says what is new.

## Setup

### 1. Get your SDK key

Sign up at [dashboard.adto.app](https://dashboard.adto.app/login?tab=signup&utm_source=adto-ios&utm_medium=readme) and pick a username. Your links will be on
`YOUR_USERNAME.adto.app`. Your **SDK key** (`adto_pub_…`) is in **Dashboard → Settings → Developers → SDK keys**.

Only the SDK key goes in the app. The account key (`adto_…`) is for servers and must stay secret. For debug
builds, use a [test key](#use-a-test-key).

### 2. Add your app to the dashboard

In [Dashboard → Apps](https://dashboard.adto.app/dashboard/apps), add your app and save these fields:

| Field | What to enter |
|---|---|
| **iOS bundle ID** | The bundle ID of your target, such as `com.example.myapp` |
| **Apple Team ID** | 10 letters and digits, in your Apple Developer account under Membership |
| **App Store URL** | Where people without the app go |
| **iOS app scheme** | Your URL scheme without `://`, such as `myapp`. Leave it empty if you have none. |

Then select **Verify** next to **Universal Links file**. iOS reads this file to learn which app may open your links.

### 3. Let your app open your links

In Xcode, open your target, then **Signing & Capabilities → + Capability → Associated Domains**, and add
`applinks:YOUR_USERNAME.adto.app`. Associated Domains needs a paid Apple Developer membership. Your entitlements file
then has:

```xml
<key>com.apple.developer.associated-domains</key>
<array>
  <string>applinks:YOUR_USERNAME.adto.app</string>
</array>
```

Write the whole host: `applinks:*.adto.app` does not work. If Debug and Release have their own entitlements files, add it
to both. iOS reads the **Universal Links file** when the app is installed or updated, so after a change delete the app
and install it again.

If you use a URL scheme, add it under **Info → URL Types**, or in `Info.plist`:

```xml
<key>CFBundleURLTypes</key>
<array>
  <dict>
    <key>CFBundleURLSchemes</key>
    <array>
      <string>myapp</string>
    </array>
  </dict>
</array>
```

### 4. Start the SDK

Start it once, when the app starts. `initialize` returns at once and never throws. In SwiftUI:

```swift
import AdtoSDK
import SwiftUI

@main
struct ExampleApp: App {
  init() {
    Adto.shared.initialize(AdtoConfig(apiKey: "adto_pub_your_sdk_key"))
  }

  var body: some Scene {
    WindowGroup { RootView() }  // RootView comes in the next section.
  }
}
```

In UIKit:

```swift
import AdtoSDK
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    Adto.shared.initialize(AdtoConfig(apiKey: "adto_pub_your_sdk_key"))
    return true
  }
}
```

### 5. Make a link to test with

In **Dashboard → Links**, make a link. Under **Advanced options**, set its
**iOS deep link path** to a place in your app, such as `products/42`.
Your app gets it as `linkResolution.deepLinkPath`. Below, `YOUR_SLUG` is this link.

## Open links

Pass the addresses that iOS gives your app to the SDK. It gives the AdTo links back in `linkClicks`, both when a
link starts the app and when the app is already running. First, turn a link into a route:

```swift
import AdtoSDK
import SwiftUI

@MainActor
final class Router: ObservableObject {
  @Published var route: String?  // The screen to show, such as "products/42".

  func followLinks() async {
    // Links from handleUrl go to its caller, so they are left out here.
    for await click in Adto.shared.linkClicks where !click.inApp {
      open(click)
    }
  }

  func open(_ click: AdtoLinkClick) {
    // The route in the tapped address, or else the one saved with the link.
    if let route = click.clickParams?.deepLink ?? click.linkResolution?.deepLinkPath {
      self.route = route
    }
  }
}
```

Then connect it. In SwiftUI:

```swift
import AdtoSDK
import SwiftUI

struct RootView: View {
  @StateObject private var router = Router()

  var body: some View {
    ZStack {
      Text(router.route.map { "Screen for \($0)" } ?? "Home")  // Your own screens.
    }
    .onOpenURL { Adto.shared.receive($0) }
    .task { await router.followLinks() }
  }
}
```

In UIKit, with a scene delegate:

```swift
import AdtoSDK
import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private let router = Router()
  private var links: Task<Void, Never>?

  // The app starts, with or without a link.
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
  ) {
    Adto.shared.receive(connectionOptions)
    // Make your window here, and show the screen for router.route in it.
    links = Task { [router] in await router.followLinks() }
  }

  // A link comes while the app runs: first a web link, then one with your URL scheme.
  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    Adto.shared.receive(userActivity)
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    Adto.shared.receive(URLContexts)
  }

  func sceneDidDisconnect(_ scene: UIScene) {
    links?.cancel()
  }
}
```

<details>
<summary>In UIKit, without a scene delegate</summary>

This is only for apps built with Xcode 26. An app built with Xcode 27 or later must use scenes, or iOS 27 does not start
it. Add these to your `AppDelegate`, and start `followLinks()` where you make your window:

```swift
func application(
  _ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]
) -> Bool {
  Adto.shared.receive(url)
  return true
}

func application(
  _ application: UIApplication, continue userActivity: NSUserActivity,
  restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
) -> Bool {
  Adto.shared.receive(userActivity)
  return true
}
```

</details>

- A link comes to `linkClicks` after your app's first screen, so show that screen at once and open the route when it
  comes.
- `linkResolution` is what is saved with the link: `deepLinkPath`, `metadata` and more. The app waits for it for up
  to 4 seconds, and at the very first launch for up to 2.5 seconds more. It is `nil` when no answer came, and when
  [collection is off](#consent).
- `clickParams` is what the tapped address carries: `deepLink` (from `adto_deeplink`), `campaign`, `query` and more.
- A link that comes before your loop runs waits for it for up to 60 seconds. Only the newest one waits.
- The same address again within 10 seconds counts as one tap.
- AdTo's pages can also open the app with your URL scheme. Such a link looks like
  `myapp://products/42?adto_l=YOUR_USERNAME/YOUR_SLUG`, and comes in `linkClicks` too. It needs the `adto_l`.
- The SDK leaves other addresses alone, such as the return from a sign-in. Handle them as before.

### Your own link domain

If your links are on a domain such as `links.example.com`, add `applinks:links.example.com` to the Associated
Domains too, and list the domain when you start the SDK:

```swift
var config = AdtoConfig(apiKey: "adto_pub_your_sdk_key")
config.linkDomains = ["links.example.com"]
Adto.shared.initialize(config)
```

Without the list, a link on this domain can be lost at the first launch. To connect a domain, see [Custom domains](https://docs.adto.app/links/custom-domains/).

### Links inside your app

When the user taps a link inside your app, for example in a chat, iOS does not send it to your app. Ask the SDK:

```swift
func openInApp(_ url: URL, with router: Router) async {
  if let click = await Adto.shared.handleUrl(url) {
    router.open(click)
  } else {
    await UIApplication.shared.open(url)  // Not an AdTo link.
  }
}
```

<details>
<summary>Ask once for the link that started the app</summary>

```swift
if let click = await Adto.shared.getInitialLink() {
  router.open(click)
}
```

Open the first link from here or from `linkClicks`, not from both. The answer comes only after the app's first screen,
so do not wait for it before you show one. With `receive(connectionOptions)` you get `nil` at once when there is no
link. Without it, as in SwiftUI, `nil` takes up to 2.5 seconds after the first screen.

`handleUrl` waits for the first screen too. At most 50 links wait there, and then the oldest one is dropped.

</details>

## Install attribution

A new user taps your link, installs the app and opens it. The SDK registers the install at the first screen, and
`installs` gives the answer:

```swift
import AdtoSDK

extension Router {
  // A new loop first gets the current answer again, so remember that the link was opened.
  // Save this (UserDefaults) if it must hold after a restart too.
  private static var hasOpenedInstallLink = false

  func followInstall() async {
    for await install in Adto.shared.installs {
      if install.matched {
        print("This install came from \(install.slug ?? "a link")")
      }
      if let route = install.routing?.deepLink ?? install.deepLink, !Self.hasOpenedInstallLink {
        Self.hasOpenedInstallLink = true
        self.route = route
      }
    }
  }
}
```

Start it next to `followLinks()`, in its own `.task` or `Task`.

- **`matched`** says that the install counts for the link. `matchConfidence` is then `guaranteed` or `high`.
- **The route can be there without `matched`**, when the match is good enough to open a screen but not to count.
- A better answer can come later, for example when the user allows the paste late.
- Without a connection the SDK tries again, also at later launches, for up to 14 days.
- `currentInstall` is the last answer of this launch.

`installs` usually answers only at the first launch. Later, ask with `getAttributionData()`:

```swift
do {
  let install = try await Adto.shared.getAttributionData()
  print(install?.matched == true ? "From \(install?.slug ?? "a link")" : "From no link")
} catch {
  print("No answer: \(error.localizedDescription)")
}
```

It is `nil` when the server knows no install, or when collection is off. At the first launch use `installs`: until the
install is registered, this call gives `nil` or the answer about an earlier install on this phone.

### The copied link

The App Store does not tell your app which link was tapped. So AdTo's page can copy the link before the App Store
opens, and the SDK reads it at the first launch. To show that page for all taps, turn on **iOS tap-to-store** in
**Dashboard → Apps → your app → Advanced**.

From iOS 16 on, iOS can ask the user to allow the paste. The install waits up to 6 seconds for the user's answer, and
a later one still counts. To never read the pasteboard, leave it out of the `collect` setting, which is an exact list:

```swift
config.collect = [.deviceTier]
```

This also turns off Apple Ads and [Apple's ad reports](#apples-ad-reports). Adding `.appleSearchAdsToken` explicitly enables reads even on older installs and
overrides the dashboard switch. On iOS 16.1 through 16.5 those reads can reset SKAdNetwork conversion values.

Then also set **Pasteboard read at first launch** to **Off** in **Dashboard → Apps → your app → Advanced**. Otherwise
iPhone taps still get a page that copies a link which nothing reads.

### Apple Ads

AdTo shows which Apple Ads campaign brought an install. The SDK reads Apple's token for it at the first launch. This is
on by default. The user sees no question, and this needs no advertising id.

To turn it off, use the **Apple Ads** switch in **Dashboard → Integrations → Apple Ads**, or a `collect` list
without `.appleSearchAdsToken`:

```swift
config.collect = [.deviceTier, .pasteboard]
```

To prevent the SDK from reading or sending the token even on the first launch, set `collect` without
`.appleSearchAdsToken`. The dashboard switch takes effect once the SDK receives the setting. Before then, the SDK may
send a token, which the server discards when the switch is off. By default only new installs send it.

The list is exact and goes before the dashboard, so `.pasteboard` here turns the paste on whatever the dashboard says.

While Apple Ads is on, include **Advertising Data** in your App Store privacy answers.

The answer is in `install.appleSearchAds`. While its `status` is `pending`, call `getAttributionData()` at a later
launch.

### Apple's ad reports

Apple can send you copies of the reports that ad networks get about your installs, from SKAdNetwork and
AdAttributionKit. The next version can start them. To have the copies sent to AdTo, add both keys to your app's
`Info.plist`, at the top level:

```xml
<key>NSAdvertisingAttributionReportEndpoint</key>
<string>https://adto.app</string>
<key>AttributionCopyEndpoint</key>
<string>https://adto.app</string>
```

Apple sends nothing until your app has set its conversion value once. So on the first launch of a new install the SDK
sets it to 0, one time, without a coarse value and without a lock. This needs iOS 15.4 and asks the user nothing.
For that the SDK links StoreKit, which is part of iOS, in every app.

The SDK leaves it alone when:

- **`Info.plist` has neither key.**
- **The app was on the phone before it had this SDK.** The SDK compares the date of the build with the date of the
  install. A build that is more than an hour newer is an update, so users who get the SDK that way do not count. Nor do
  users who first say yes to collection after such an update. One case looks like a new install: an update within that
  hour, or one that you built before the user installed the app. If the version before had an SDK that set conversion
  values and this version no longer has it, the 0 can replace that SDK's value for these users. Keep `.appleAdReports`
  out of your `collect` list in that one version.
- **The install is 60 days old.** Apple takes no first value after that.
- **Collection is off.** With `enabled: false` it waits for the user's yes.
- **You turned it off,** with a `collect` list without `.appleAdReports` or in your AdTo account. The SDK asks for
  that setting before it does anything. When it has no connection at the first launch, a later one does it.
- **Another SDK in your app sets conversion values:** Adjust, AppsFlyer, Singular, Branch, Kochava, Tenjin, Google
  Analytics for Firebase, Meta, TikTok, Airbridge, AppMetrica, Affise, justtrack, SolarEngine, AdTrace, Snap App Ads
  Kit, Linkrunner, Freshpaint, or a SKAdNetwork package for React Native or Expo. That SDK can start the reports then.

**When another SDK is in your app but its SKAdNetwork part is off, nobody starts the reports.** Turn on `debugLogging`
and look for `left_to_…` in the log of a new install, such as `Apple's reports about ads: left_to_adjust`. For Meta and
Google the SDK sees it when your `Info.plist` has `FacebookSKAdNetworkReportEnabled` or
`GOOGLE_ANALYTICS_REGISTRATION_WITH_AD_NETWORK_ENABLED` set to `NO`. For the others, or when you turned it off in code,
add `.appleAdReports` to your `collect` list. Then the SDK sets the value next to any of them.

> [!WARNING]
> - **Add `.appleAdReports` next to another SDK only when the SKAdNetwork part of that SDK is off.** Otherwise the 0 can
>   replace a value that the other SDK has set, and its reports are wrong.
> - **This can't be taken back.** `setEnabled(false)` stops it only before it happened.
> - **If your own code sets conversion values,** the SDK can't see that, and its 0 could replace your value. Then use a
>   `collect` list without `.appleAdReports`.

The registration of the install tells AdTo how it went, such as `registered`, `no_endpoint` or `left_to_meta`, and the
code of the error when iOS answers with one. It also says whether `Info.plist` has AdTo's address under both keys or
under one, only another address, or none. Another address is never sent.

**The SDK can tell you when the lines are missing.** When you have begun the setup in the dashboard, it prints what is
missing once in each launch with `debugLogging`, and [`diagnostics()`](#check-the-setup) lists it. Each key is for
another of Apple's two frameworks, so with one line AdTo gets only a part of the reports. Each key takes one address: if
another tool's address is there, replacing it stops the reports to that tool.

### Advertising ID (IDFA)

`AdtoSDK` never reads the advertising ID. If you want it with your installs, use the second product of this package,
**AdtoAdId**, which comes with the next version. Only add it if you need the ID: it links Apple's AdSupport and
AppTrackingTransparency, and its privacy manifest says that your app tracks.

1. Add the product **AdtoAdId** to your app's target, beside **AdtoSDK**. In a `Package.swift`, that is
   `.product(name: "AdtoAdId", package: "adto-ios")`.
2. Say in `Info.plist` why you ask. Without this text iOS would end the app, so the SDK then does not ask:

   ```xml
   <key>NSUserTrackingUsageDescription</key>
   <string>This shows us which ads bring people to the app.</string>
   ```

3. Start with collection off, ask, and then turn collection on:

   ```swift
   import AdtoAdId
   import AdtoSDK
   import Foundation

   /// Asks Apple's question, then turns collection on. Only until that worked once: after it the
   /// SDK's saved answer counts, so a later `setEnabled(false)` of your own stays a no.
   func startCollection() async {
     let key = "adtoCollectionStarted"
     guard !UserDefaults.standard.bool(forKey: key) else { return }
     await AdtoAdId.requestTracking()
     do {
       try await Adto.shared.setEnabled(true)
       UserDefaults.standard.set(true, forKey: key)
     } catch {
       // Not saved. The next launch tries again.
     }
   }
   ```

   In SwiftUI:

   ```swift
   import AdtoAdId
   import AdtoSDK
   import SwiftUI

   @main
   struct ExampleApp: App {
     init() {
       var config = AdtoConfig(apiKey: "adto_pub_your_sdk_key", enabled: false)
       config.advertisingIdProvider = AdtoAdId.provider
       Adto.shared.initialize(config)
     }

     var body: some Scene {
       WindowGroup {
         RootView().task { await startCollection() }
       }
     }
   }
   ```

   In UIKit, use the same `config` in your `AppDelegate`, and call it in your `SceneDelegate`, where you also
   [pass on the links](#open-links):

   ```swift
   func scene(
     _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
   ) {
     Adto.shared.receive(connectionOptions)
     // Make your window here.
     Task { await startCollection() }
   }
   ```

   An app without scenes calls it in `application(_:didFinishLaunchingWithOptions:)`, after `initialize`.

> [!WARNING]
> `startCollection()` turns collection on whatever the user answers to Apple's question, and undoes a no from before it
> first ran. If your app has its [own consent question](#consent) or a switch to opt out, call it only when the user said
> yes there.

- **The ID goes only with the registration of the install.** The server does not take it later. So the user must answer
  before `setEnabled(true)`, as above. An install that is already registered never gets one,
  such as that of a user who had your app before you added this.
- Until the answer, nothing is reported, and links come without `linkResolution`. Do not wait with `initialize` itself:
  links that open the app before it are lost.
- When the user says no, the install is registered all the same, with the note that tracking is limited and no ID.
- iOS shows the question only while the app is active. `requestTracking()` waits for that, so an early call is safe, and
  two calls at once ask once. It returns `.notDetermined` when the user has not answered; then call it again later.
- `AdtoAdId.trackingStatus()` gives the answer without asking.
- Your own provider works too. A blank ID or one of zeros counts as limited and is not sent.
- With a `collect` list, add `.adId` to it. Without `.adId` no ID is read.

**App Store Connect:** under **App Privacy**, declare **Device ID** as linked to the user and **used for tracking**, for
Analytics and Developer's Advertising or Marketing. Without this product, Device ID is not used for tracking by the SDK.

## Customers and events

Call `identify` after a sign-up or sign-in, and at launch when the user is still signed in. Call `logout` when they
sign out.

```swift
Adto.shared.identify(customerId: user.id, name: user.name, email: user.email, signInMethod: .google)

await Adto.shared.logout()
```

Leave out what you do not know. Pass `signInMethod` only right after a sign-up or sign-in.

```swift
Adto.shared.trackEvent("level_up", data: ["level": 3, "character": "wizard"])
Adto.shared.trackScreenView("product", params: ["id": 42])
```

A variable needs its type: `["price": .double(price), "name": .string(name)]`.

Report each purchase and renewal with `trackConversion`:

```swift
import AdtoSDK
import StoreKit

func report(_ result: VerificationResult<Transaction>, price: Double, currency: String) {
  guard case .verified(let transaction) = result else { return }
  Adto.shared.trackConversion(
    revenue: price,
    currency: currency,
    productId: transaction.productID,
    transactionId: String(transaction.id),  // The same purchase again counts once.
    originalTransactionId: String(transaction.originalID),
    store: .appStore,
    purchaseType: .subscription,
    appStoreJWS: result.jwsRepresentation  // The server checks Apple's signature.
  )
}
```

For a refund, add `transactionType: .refund` and pass the amount that was given back. The server refuses sandbox
purchases with a live key, so test them with a [test key](#use-a-test-key).

- Events are sent every 30 seconds, or as soon as 20 wait. After a failed send they wait for the next regular one.
  `await Adto.shared.flush()` sends them now.
- Without a connection they wait on the phone for up to 7 days, at most 1,000 of them.
- An event over 32 KB is dropped.

More: [Events](https://docs.adto.app/sdk/events/) and [Revenue](https://docs.adto.app/sdk/revenue/).

## Consent

If you must ask the user first, start with collection off, and pass on every answer:

```swift
Adto.shared.initialize(AdtoConfig(apiKey: "adto_pub_your_sdk_key", enabled: false))
```

```swift
func userAnswered(_ isAllowed: Bool) async {
  do {
    try await Adto.shared.setEnabled(isAllowed)
  } catch {
    print("The answer could not be saved: \(error.localizedDescription)")  // Try again later.
  }
}
```

- **Before the answer** nothing is reported. Events wait on the phone. The last 10 opened links wait too, but only
  until the app is closed.
- **After a yes** the SDK registers the install and sends what waited.
- **After a no** waiting events are deleted and the customer is forgotten. After a new yes, call `identify` again.
- The answer is saved, and wins over `enabled` at every later launch.
- Links still open while collection is off, but without `linkResolution`. `createLink`, `createReferralLink` and
  `resolveLink` still go to the server when you call them.

## Create links

Each customer has one referral link. The first call makes it, and later calls give the same one. `campaign` counts only
at that first call; without it the campaign is `referral`:

```swift
let link = try await Adto.shared.createReferralLink(customerId: user.id)
share(link.url)
```

In the app of the invited user, `install.link?.referrerCustomerId` says who invited them. See
[Referral programs](https://docs.adto.app/guides/referral-programs/).

<details>
<summary>Make other links, and read a link</summary>

Other links need an SDK key with **Allow creating and changing links (links:write)**, from **Settings → Developers →
SDK keys**. Anyone can read a key out of an app, so use this only if you need it.

```swift
var request = AdtoLinkRequest(slug: "spring-sale")
request.target = "https://example.com/spring"
request.iosDeepLinkPath = "products/42"
request.androidDeepLinkPath = "products/42"
request.metadata = ["promo": "spring"]

do {
  share(try await Adto.shared.createLink(request).url)
} catch let error as AdtoError where error.statusCode == 409 {
  print("This slug is taken")
}
```

The link belongs to this app, unless you set `appId`. With all its data it can have up to 1 MB. To read a link without
counting a click:

```swift
let link = try await Adto.shared.resolveLink(username: "YOUR_USERNAME", slug: "spring-sale")
print(link.deepLinkPath ?? "No route")
```

</details>

## Privacy

Your app can choose:

- **if** the SDK collects, with `enabled` and `setEnabled` (see [Consent](#consent)).
- **what** it collects, with `collect`: `.deviceTier`, `.pasteboard`, `.appleSearchAdsToken`, `.appleAdReports` (see
  [Apple's ad reports](#apples-ad-reports)) and, with the product AdtoAdId, `.adId`.
- **whether the device id stays** when the app is installed again. `config.persistDeviceId = false` gives a new one.

The package has its own privacy manifest, and the product [AdtoAdId](#advertising-id-idfa) a second one. Read [Device data and privacy](https://docs.adto.app/sdk/device-data-and-privacy/) and
[Privacy and data](https://docs.adto.app/guides/privacy-and-data/) before you fill in the App Store privacy answers.

## Test your setup

### Use a test key

A test environment keeps your tests out of your real numbers. Create it in **Dashboard → Settings → Test
environment**, and use its key in debug builds:

```swift
#if DEBUG
var config = AdtoConfig(apiKey: "adto_pub_your_test_key")
config.environment = .test  // diagnostics() warns when the key is not a test key.
config.debugLogging = true
#else
let config = AdtoConfig(apiKey: "adto_pub_your_sdk_key")
#endif
Adto.shared.initialize(config)
```

The test environment is a separate account. Its links are on `t-YOUR_USERNAME.adto.app`, so add
`applinks:t-YOUR_USERNAME.adto.app` to the debug build. Switch to **Test** at the top of the dashboard's sidebar and
make a link there: an install with the test key never matches a link of your live account. Your apps are copied when you
create the environment, so make later changes in both.

### Check the setup

`diagnostics()` compares your app with the dashboard. Call it from a debug button, after the first screen:

```swift
func checkAdto() async {
  let report = await Adto.shared.diagnostics()
  for problem in report.startErrors + report.warnings { print("AdTo: \(problem)") }
  if report.isOK { print("AdTo: no problem found") }
}
```

| It says | What to do |
|---|---|
| `The dashboard has bundle ID …, this build is …` | Correct the bundle ID in the dashboard |
| `The URL scheme … is not in Info.plist …` | [Add the scheme](#3-let-your-app-open-your-links) to the app |
| `The link domain … is not in AdtoConfig.linkDomains …` | [List the domain](#your-own-link-domain) |
| `This build expects a test key, but …` | Use the key of the other environment |
| `Apple's ad reports do not reach AdTo yet …`, `… reach AdTo only in part …` or `… go to another tool …` | [Add the lines](#apples-ad-reports) to `Info.plist`, or turn the reports off in the dashboard |
| `The app could not be compared with the dashboard …` | Check the key and the connection, turn collection on, and try again |

It cannot see your Associated Domains. Test those with a real link on an iPhone.

With `debugLogging` the SDK also writes what it does to Xcode's console, under the subsystem `app.adto.sdk`. Look for
`The install is registered`.

### Test a link

On a simulator, use your URL scheme:

```bash
xcrun simctl openurl booted "myapp://products/42?adto_l=YOUR_USERNAME/YOUR_SLUG"
```

The screen that opens is the path saved with `YOUR_SLUG`, not the path in this command. To test without a saved path, add
`&adto_deeplink=products/42`.

On an iPhone, tap the link in Notes or Messages. Typing it into Safari does not open the app. Test with the app closed
and with the app open.

### Test an install

1. In the environment whose key this build has, save the **App Store URL**, turn on **iOS tap-to-store**, and use a link
   from there.
2. Delete the app from the iPhone.
3. Tap your link, then **Get** with your app's name. This copies the link.
4. Install the app from Xcode or the App Store, open it and allow the paste.

`installs` then gives `matched` `true` and `matchSource` `clipboard`. To test again, start at step 2 with a new tap: one
tap counts for one install. `isReinstall` can be `true` then, and that is fine.

## Go live

- [ ] **Verify** in the dashboard finds your app.
- [ ] The Release build has the Associated Domains, the live SDK key and no `debugLogging`.
- [ ] `diagnostics()` finds no problem.
- [ ] A link opens the right screen on an iPhone, with the app closed and open.
- [ ] A test install came back with `matched` `true`.
- [ ] `identify` and `trackConversion` are called, and your consent question calls `setEnabled`.
- [ ] Your privacy policy and App Store privacy answers are up to date.

## Common problems

| What you see | Why | What to do |
|---|---|---|
| A tap opens Safari, not the app | iOS has not connected the domain with your app | Check the Team ID and the Associated Domains, then install the app again. Use our [file checker](https://adto.app/tools/aasa-validator?utm_source=adto-ios&utm_medium=readme). |
| The app opens, but `linkClicks` gives nothing | The address did not reach the SDK, or it is not an AdTo link | Call `receive` in [all the places](#open-links), and list [your own domain](#your-own-link-domain) |
| `linkResolution` is `nil` | Collection is off, or no answer came in time | Use `clickParams?.deepLink`, or call `resolveLink` |
| A screen opens twice | Two loops run, or `getInitialLink` opens the link too | Open links from one place |
| On an iPad, a link opens in every window | Each scene delegate runs its own loop | Run `followLinks()` once for the app, and show the route in one window |
| `getInitialLink` or `handleUrl` does not return | They wait for the first screen | Show a screen first |
| `installs` gives nothing | The install was registered at an earlier launch, or collection is off | Call `getAttributionData()`. If collection is off, call `setEnabled(true)` first. |
| `matched` is `false` after a tap | The link was not copied, the paste was not allowed, or the app was only updated | Look at `installState` and `fraudFlags`, then [test again](#test-an-install) |
| With `debugLogging`, the log says `HTTP 401` | The server does not accept the key | Copy the SDK key again |
| `Call Adto.shared.initialize first …` | A call came before the start, and did nothing | Start the SDK earlier |
| `createLink` fails with status 403 | The key may not create links | Use a key with [links:write](#create-links) |

More: [Troubleshooting](https://docs.adto.app/guides/troubleshooting/).

## Sample app

[Example](Example/README.md) is an app with a button for each call of the SDK. It needs your own SDK key.

## More

- [Documentation](https://docs.adto.app/), with samples for Flutter and React Native. The dashboard is the same.
- [How attribution works](https://docs.adto.app/start/how-attribution-works/)
- [Changelog](CHANGELOG.md) and [Contributing](CONTRIBUTING.md)
- [MIT License](LICENSE)
