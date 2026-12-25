<p align="center">
  <a href="https://adto.app"><img src=".github/adto-readme.png" alt="AdTo: iOS SDK" width="800"></a>
</p>

# adto-ios

The native iOS SDK for [AdTo](https://adto.app): deep links and install attribution for apps
written in Swift.

**Not ready to use.** The API is there and an app compiles with it, but much of what is behind it
is missing: no install or link is reported yet, and there is no release.

For Flutter and React Native there are finished SDKs:
[flutter_adto](https://github.com/ad-to/flutter_adto) and
[react-native-adto](https://github.com/ad-to/react-native-adto).

## What works now

- The Swift package `AdtoSDK` for iOS 15 and later, in Swift 6 language mode, without dependencies.
  It needs Xcode 26 or later. So far it has only been run on simulators, not on iOS 15 to 25.
- The public API, `Adto.shared` and its types. `initialize` takes the settings and `diagnostics()`
  tells about a wrong start. The calls that make or read a link throw. The API can still change.
- Links that open the app. `linkClicks`, `getInitialLink` and `handleUrl` give the app its AdTo
  links, in order and each one once, also with collection off. A link that comes before the app
  listens waits for up to a minute. What the server knows about a link is not there yet.
  - An app with a scene delegate passes on `receive(connectionOptions)`. Then `getInitialLink`
    answers at once when there is no link. Without it, as in SwiftUI, that takes up to 1.5 seconds
    after the first screen, or 2.5 when the SDK still waits for the account's settings.
  - Otherwise `getInitialLink` does not answer in a process that never shows a screen, and neither
    does `handleUrl`. A caller that is cancelled gets nil.
  - An account with its own link domain lists it in `linkDomains`. Otherwise its links can be dropped
    until the SDK knows the account's settings.
- The choice about collection. `setEnabled` saves it, and it counts at the next launch before
  anything else happens. After `setEnabled(false)` no report leaves the phone, and what was waiting
  is deleted.
- Customers and events. `identify`, `trackEvent`, `trackConversion` and `trackScreenView` keep events
  on the phone until they are sent, also without a connection. A repeated `identify` sends nothing,
  and `logout` forgets the customer at once.
- The start: before the user sees the app, only events of an install that is already registered are
  sent. With the first screen the SDK asks for the account's settings. Events that the Flutter SDK
  left on the phone are sent.
- Inside the package, not yet for apps: the device layer, which reads the app version, install
  dates, device id, pasteboard, Apple Ads token, connection type, model, screen and language, and
  keeps the SDK's files out of backups.
- Also inside the package: signed requests to the server with their limits and clock correction.
- The privacy manifest is part of the package. The SDK does not link AdSupport or
  AppTrackingTransparency.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
