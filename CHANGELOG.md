# Changelog

All notable changes to adto-ios are listed here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0-beta.1] - Unreleased

### Added

- The Swift package `AdtoSDK` for iOS 15 and later, with its privacy manifest and no
  dependencies.
- The public API: `Adto.shared` with all its calls and types. Most calls do nothing yet.
- The choice about collection, saved on the phone and shared with the Flutter SDK. An opt-out also
  stops a request that is still waiting for its connection.
- The start: with the first screen the SDK reads the account's settings and sends the events that
  wait on the phone. It sends no event for a new install before the user sees the app.
- Links that open the app reach it, through `linkClicks`, `getInitialLink` and `handleUrl`: in
  order, once, and also with collection off. They are not reported yet and come without
  `linkResolution`.
- Inside the package: signed requests, the correction of a wrong phone clock, the queue of events
  and the rules for link addresses.
