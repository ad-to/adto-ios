<p align="center">
  <a href="https://adto.app"><img src=".github/adto-readme.png" alt="AdTo: iOS SDK" width="800"></a>
</p>

# adto-ios

The native iOS SDK for [AdTo](https://adto.app): deep links and install attribution for apps
written in Swift.

**Not released yet.** The SDK has all its parts, but it has not been tried on a real iPhone or
against the live server.

For Flutter and React Native there are finished SDKs:
[flutter_adto](https://github.com/ad-to/flutter_adto) and
[react-native-adto](https://github.com/ad-to/react-native-adto).

## What it does

- The Swift package `AdtoSDK` for iOS 15 and later, in Swift 6 language mode, without dependencies.
  It needs Xcode 26 or later. So far it has only been run on simulators, not on iOS 15 to 25.
- The public API, `Adto.shared` and its types. `initialize` takes the settings. The API can still
  change.
- Links that open the app. `linkClicks`, `getInitialLink` and `handleUrl` give the app its AdTo
  links, in order and none twice, also with collection off. A link that comes before the app
  listens waits for up to a minute; only the newest one does. At most 50 links wait for the first
  screen or the account's settings, and then the oldest one is dropped.
  - Each link is reported when collection is on, and the app gets it with `linkResolution`, which
    says where it leads. The app waits for that for four seconds at most. Later events name the link.
  - An app with a scene delegate passes on `receive(connectionOptions)`. Then `getInitialLink`
    answers at once when there is no link. Without it, as in SwiftUI, that takes up to 1.5 seconds
    after the first screen, or 2.5 when the SDK still waits for the account's settings.
  - Otherwise `getInitialLink` does not answer in a process that never shows a screen, and neither
    does `handleUrl`. A caller that is cancelled gets nil.
  - An account with its own link domain lists it in `linkDomains`. Otherwise its links can be dropped
    until the SDK knows the account's settings.
- Links that the app makes or reads: `createLink`, `createReferralLink` and `resolveLink`. They work
  before the first screen and with collection off. A key in an app can only make links when the
  account allows it. A new link belongs to the app that makes it when AdTo knows its bundle ID,
  unless `appId` names another one. With all its data it can have up to 1 MB.
- The choice about collection. `setEnabled` saves it, and it counts at the next launch before
  anything else happens. After `setEnabled(false)` no report leaves the phone, and what was waiting
  is deleted.
- Customers and events. `identify`, `trackEvent`, `trackConversion` and `trackScreenView` keep events
  on the phone until they are sent, also without a connection. A repeated `identify` sends nothing,
  and `logout` forgets the customer at once.
- The start: before the user sees the app, only events of an install that is already registered are
  sent. With the first screen the SDK asks for the account's settings. Events that the Flutter SDK
  left on the phone are sent.
- The install: it is registered once, with the first screen, and tried again when that fails.
  `installs` and `currentInstall` give the server's answer. An app that comes from the Flutter SDK
  keeps its install.
- What brought the install: at each launch until the install is registered, the SDK looks for an AdTo
  link that the user copied on the link's page. iOS can ask the user first. The install waits up to
  six seconds for the answer, and a later one is sent after it. Any other text stays on the phone. The
  link is removed from the pasteboard when it led to the install and nothing was copied since. The
  account's settings or `collect` turn this off. With `.appleSearchAdsToken` in `collect` the Apple
  Ads token is sent too, by a later launch when it was not there in time.
- `getAttributionData` gives the server's answer about the install at a later launch too. It asks by
  the device id, or by the install when the app does not let the SDK collect that. With collection off
  it asks nothing. It does not wait for the registration: until then it gives nil, or the answer about an
  earlier install on this phone. At the first launch use `installs`.
- `diagnostics()` says what is set up wrongly: a start that failed, another AdTo SDK in the same app,
  a key of the wrong environment, and a bundle ID, URL scheme or link domain that is not as in the
  dashboard. It sends nothing. It compares with the settings that the SDK last got from the server,
  waits up to 2.5 seconds for ones that are on their way, and says so when there are none.
- An app can have only one AdTo SDK: when another one has left its mark first, this one says so and does
  not start. The published Flutter and React Native SDKs do not leave that mark yet, so do not add this
  SDK to an app that has one of them.
- Once a day the server hears that the phone was active, if the app lets the SDK collect the device
  id.
- Inside the package: the device layer, which reads the app version, install dates, device id,
  connection type, model, screen and language for the install, and keeps the SDK's files out of
  backups.
- Also inside the package: signed requests to the server with their limits and clock correction.
- The privacy manifest is part of the package. The SDK does not link AdSupport or
  AppTrackingTransparency.

## Sample app

[Example](Example/README.md) is an app with a button for each call of the SDK. It needs your own SDK key.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
