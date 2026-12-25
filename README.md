<p align="center">
  <a href="https://adto.app"><img src=".github/adto-readme.png" alt="AdTo: iOS SDK" width="800"></a>
</p>

# adto-ios

The native iOS SDK for [AdTo](https://adto.app): deep links and install attribution for apps
written in Swift.

**Not ready to use.** The API is there and an app compiles with it, but most of what is behind it
is missing: it registers installs, but no event or link is reported yet, and there is no release.

For Flutter and React Native there are finished SDKs:
[flutter_adto](https://github.com/ad-to/flutter_adto) and
[react-native-adto](https://github.com/ad-to/react-native-adto).

## What works now

- The Swift package `AdtoSDK` for iOS 15 and later, in Swift 6 language mode, without dependencies.
  It needs Xcode 26 or later. So far it has only been run on simulators, not on iOS 15 to 25.
- The public API, `Adto.shared` and its types. `initialize` takes the settings and `diagnostics()`
  tells about a wrong start. The calls for customers, events and links do nothing yet, and those
  that make or read a link throw. The API can still change.
- The choice about collection. `setEnabled` saves it, and it counts at the next launch before
  anything else happens. After `setEnabled(false)` no report leaves the phone, and what was waiting
  is deleted.
- The start: before the user sees the app, only events of an install that is already registered are
  sent. With the first screen the SDK asks for the account's settings. Events that the Flutter SDK
  left on the phone are sent.
- The install: it is registered once, with the first screen, and tried again when that fails.
  `installs` and `currentInstall` give the server's answer. An app that comes from the Flutter SDK
  keeps its install. The link on the pasteboard and the Apple Ads token are not sent yet, so the
  server cannot always tell which link brought the install.
- Once a day the server hears that the phone was active, if the app lets the SDK collect the device
  id.
- Inside the package: the device layer, which reads the app version, install dates, device id,
  connection type, model, screen and language for the install, and keeps the SDK's files out of
  backups. It can also read the pasteboard and the Apple Ads token, which nothing uses yet.
- Also inside the package: signed requests to the server with their limits and clock correction, the
  queue that keeps events until they are sent, and the rules that decide which addresses are AdTo
  links. No call of an app puts an event into the queue yet.
- The privacy manifest is part of the package. The SDK does not link AdSupport or
  AppTrackingTransparency.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
