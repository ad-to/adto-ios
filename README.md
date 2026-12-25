# adto-ios

The native iOS SDK for [AdTo](https://adto.app): deep links and install attribution for apps
written in Swift.

**Not ready to use.** This repository has the base that the SDK is built on. There is no public API
yet, nothing is sent to a server, and there is no release.

For Flutter and React Native there are finished SDKs:
[flutter_adto](https://github.com/ad-to/flutter_adto) and
[react-native-adto](https://github.com/ad-to/react-native-adto).

## What works now

- The Swift package `AdtoSDK` for iOS 15 and later, in Swift 6 language mode, without dependencies.
  It needs Xcode 26 or later. So far it has only been run on simulators, not on iOS 15 to 25.
- Inside the package, not yet for apps: the device layer, which reads the app version, install
  dates, device id, pasteboard, Apple Ads token and connection type, and keeps the SDK's files out
  of backups.
- The privacy manifest is part of the package. The SDK does not link AdSupport or
  AppTrackingTransparency.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
