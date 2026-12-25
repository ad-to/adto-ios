# Contributing to adto-ios

This is one of several AdTo SDKs. They share files and behave the same, so a change here often
belongs in [flutter_adto](https://github.com/ad-to/flutter_adto) first.

Never report a security problem in public. Write to hello@adto.app with `SECURITY` in the subject.

## Layout

| Path | What it is |
|---|---|
| `Sources/AdtoSDK/` | The SDK, in Swift 6 language mode |
| `Sources/AdtoSDK/Adto*.swift` | Everything public. `Adto` passes each call on to `Core` |
| `Sources/AdtoSDK/Internal/` | `AdtoLine` runs the SDK's work in order, `Core` holds its state. `Seams.swift` has the protocols for everything outside, `Slots.swift` those for the parts behind `Core`. `Wire.swift` reads the server's answers |
| `Sources/AdtoSDK/Network/` | `ApiClient` signs and sends requests, `ServerClock` corrects the phone's clock, `RetryPolicy` says what is sent again, `UrlSessionTransport` is the real network |
| `Sources/AdtoSDK/Settings/` | The account's settings: the model, the saved copy and the request |
| `Sources/AdtoSDK/Links/` | Which addresses are AdTo links, and which came twice |
| `Sources/AdtoSDK/Device/` | The device layer. `DeviceAccess` is the protocol, `SystemDevice` the real phone |
| `Sources/AdtoSDK/State/` | The SDK's files on the phone |
| `Sources/AdtoShared/Copied/` | **Copied from flutter_adto. Do not edit here.** Swift 5 language mode |
| `Sources/AdtoShared/SharedReads.swift` | Passes calls on to the copied files, whose types are internal |
| `Tests/AdtoSDKTests/` | Tests that need no iPhone. They run on macOS and on the simulator |
| `Tests/AdtoSDKTests/Support/` | The fake server, clock, disk and phone, and `Harness`, which puts the whole SDK on them. `LocalServer` is a real server on this machine, for the tests of the real network |
| `Tests/Shared/`, `Tests/Fixtures/` | **Copied from flutter_adto. Do not edit here.** |
| `HostTests/` | A package that compiles the same files for macOS, through symlinks |
| `TestApp/` | An app for the tests that need the Keychain, the pasteboard or an app bundle |

## Checks

CI runs these. You need Xcode 26 and macOS 15 or later; the format and the public API are checked with Xcode 27.

```sh
tool/format.sh --check          # without --check it formats
tool/sync_shared.sh --check     # needs flutter_adto next to this repository, or FLUTTER_ADTO_REPO

# Tests on macOS, in seconds
swift test --package-path HostTests --scratch-path build/host -Xswiftc -warnings-as-errors

# All tests on a simulator
xcodebuild test -project TestApp/TestApp.xcodeproj -scheme TestApp \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' -derivedDataPath build/simulator \
  SWIFT_TREAT_WARNINGS_AS_ERRORS=YES SWIFT_SUPPRESS_WARNINGS=NO

# A release build for a device, and what is in it
xcodebuild build -project TestApp/TestApp.xcodeproj -scheme TestApp -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/release \
  CODE_SIGNING_ALLOWED=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=YES SWIFT_SUPPRESS_WARNINGS=NO
tool/check_build.sh build/release/Build/Products/Release-iphoneos
tool/check_api.sh build/release/Build/Products/Release-iphoneos    # --update accepts a change
```

## Rules

- **Copied files change in flutter_adto first.** Then put the new commit in
  `tool/shared-source.txt` and run `tool/sync_shared.sh`. Use a commit of its `main` branch or a
  release: GitHub also serves commits of forks, so look at that line in a review.
- **Names on the phone never change:** the folder `adto`, the `.adto_*` files and the Keychain
  service `app.adto.sdk` with its entries. All AdTo SDKs use them. A renamed one counts existing
  users as new installs.
- **State belongs to the line.** `Core` and what is behind it run on `AdtoLine` only, one command
  after the other, and no command waits. What waits is a job (`Core.start`): it holds no state and
  comes back with `line.run`.
- **A no counts at once.** Every report needs a permit (`Core.permit`), which the transport asks
  again directly before it sends.
- **No test sleeps.** `Harness.settle` waits until nothing can go on, and `advance` lets time pass.
  A new `Task {}` is not seen by it, so the SDK starts jobs through `JobRunner` only.
- **No test leaves this machine.** The real network is tested against `LocalServer`, not with a
  `URLProtocol`: sign-in headers, redirects, slow answers and closed connections are handled below
  that.
- **Nothing blocks the main thread.** A read that can wait goes through `offMain`; UIKit that needs
  the main thread goes through `onMain`.
- **The phone can answer anything.** A missing or wrong value is nil, never a crash.
- **No advertising id.** The SDK never links AdSupport or AppTrackingTransparency.
- What the SDK reads must be in the privacy manifest.
- The version is in `Sources/AdtoSDK/SDKVersion.swift` only. `CHANGELOG.md` has an entry for it.
- A bug fix starts with a test that fails without it.
- Comments and test names say what and why in words, without ticket or plan numbers.

Commit messages start with `feat:`, `fix:`, `docs:`, `test:`, `ci:` or `chore:`.

Your contribution is licensed under the [MIT License](LICENSE).
