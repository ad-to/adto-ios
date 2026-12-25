# adto-ios

The native iOS SDK for [AdTo](https://adto.app): deep links and install attribution for apps
written in Swift.

**Not ready to use.** The API is there and an app compiles with it, but almost nothing is behind it
yet: no install, event or link is reported, nothing is sent to a server, and there is no release.

For Flutter and React Native there are finished SDKs:
[flutter_adto](https://github.com/ad-to/flutter_adto) and
[react-native-adto](https://github.com/ad-to/react-native-adto).

## What works now

- The Swift package `AdtoSDK` for iOS 15 and later, in Swift 6 language mode, without dependencies.
  It needs Xcode 26 or later. So far it has only been run on simulators, not on iOS 15 to 25.
- The public API, `Adto.shared` and its types. `initialize` takes the settings, `setEnabled` and
  `isEnabled` work until the app is closed, and `diagnostics()` tells about a wrong start. The other
  calls do nothing yet, and those that make or read a link throw. The API can still change.
- Inside the package, not yet for apps: the device layer, which reads the app version, install
  dates, device id, pasteboard, Apple Ads token, connection type, model, screen and language, and
  keeps the SDK's files out of backups.
- Also inside the package: signed requests to the server with their limits and clock correction, the
  account's settings, and the rules that decide which addresses are AdTo links. No part of the SDK
  uses them from an app yet, so an app still sends nothing.
- The privacy manifest is part of the package. The SDK does not link AdSupport or
  AppTrackingTransparency.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
