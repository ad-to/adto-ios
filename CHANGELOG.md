# Changelog

All notable changes to adto-ios are listed here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0-beta.1] - Unreleased

### Added

- The Swift package `AdtoSDK` for iOS 15 and later, with its privacy manifest and no
  dependencies.
- The public API: `Adto.shared` with all its calls and types. Most calls do nothing yet, and
  nothing is sent to a server.
- Inside the package: signed requests, the correction of a wrong phone clock, the account's settings
  and the rules for link addresses. An app does not reach them yet.
