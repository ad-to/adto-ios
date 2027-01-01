# Contributing to adto-ios

This is one of several AdTo SDKs. They share files and behave the same, so a change here often
belongs in [flutter_adto](https://github.com/ad-to/flutter_adto) first.

Never report a security problem in public. Write to hello@adto.app with `SECURITY` in the subject.

## Layout

| Path | What it is |
|---|---|
| `Sources/AdtoSDK/` | The SDK, in Swift 6 language mode |
| `Sources/AdtoSDK/Adto*.swift` | Everything public. `Adto` passes each call on to `Core` |
| `Sources/AdtoSDK/Internal/` | `AdtoLine` runs the SDK's work in order, `Core` holds its state, answers for the choice about collection and starts the parts behind it. `Seams.swift` has the protocols for everything outside, `Slots.swift` those for the parts behind `Core`. `Waits.swift` has the waits that an opt-out ends, `AppStarts.swift` tells when the user sees the app. `Wire.swift` reads the server's answers. `SDKMark.swift` tells whether another AdTo SDK has started in the same app |
| `Sources/AdtoSDK/Network/` | `ApiClient` signs and sends requests, `ServerClock` corrects the phone's clock, `RetryPolicy` says what is sent again, `UrlSessionTransport` is the real network |
| `Sources/AdtoSDK/Settings/` | The account's settings: the model, the saved copy and the request |
| `Sources/AdtoSDK/Install/` | `InstallRegistrar` registers the install and says when it is tried again, `InstallStateStore` keeps how far that is, `InstallBody` says what is sent, `AppleAdReports` lets Apple's reports about ads begin, `DevicePing` counts the active days |
| `Sources/AdtoSDK/Claims/` | What the pasteboard and Apple Ads know about the install. `LateClaims` gives it to the registration or claims it later, `PasteboardGate` reads and clears the pasteboard and says which links count |
| `Sources/AdtoSDK/Events/` | `Telemetry` makes the events of the app's calls, with `EventMetadata` and `ScreenParams` for its values. `EventQueue` keeps them on the phone until they are sent, `EventSender` sends a batch |
| `Sources/AdtoSDK/Insight/` | What the app can ask about: `AttributionRead` asks the server for the attribution, `Diagnostics` compares the app with the account's settings |
| `Sources/AdtoSDK/Links/` | Which addresses are AdTo links, and which came twice. `LinkPipeline` takes a link from its arrival to the app and knows which one started it, `LinkDelivery` keeps the order and holds the newest link for the first listener. `ServerLinkReports` tells the server about a link and asks where it leads, behind the protocol `LinkReports`. `LinkApi` has the app's own calls about links |
| `Sources/AdtoSDK/Device/` | The device layer. `DeviceAccess` is the protocol, `SystemDevice` the real phone, `DeviceValues` what several reports share |
| `Sources/AdtoSDK/State/` | The SDK's files on the phone. `SdkStateStore` has the choice, the customer, the install id and the last link |
| `Sources/AdtoAdId/` | The second product, for apps that want the advertising id. `Tracking` decides when the id is given and when the user is asked, `Activation` waits for the app, `SystemTrackingPhone` is the real iOS. It has its own privacy manifest |
| `Sources/AdtoShared/Copied/` | **Copied from flutter_adto. Do not edit here.** Swift 5 language mode |
| `Sources/AdtoShared/SharedReads.swift` | Passes calls on to the copied files, whose types are internal |
| `Tests/AdtoSDKTests/` | Tests that need no iPhone. They run on macOS and on the simulator |
| `Tests/AdtoSDKTests/Support/` | The fake server, clock, disk and phone, and `Harness`, which puts the whole SDK on them. `StandIns` are small parts behind `Core`, for the tests of what `Core` gives them. `InstallSupport` has what the tests of the install share, `ClaimSupport` what those of the late signals do. `BehaviourFile` and `BehaviourRun` run the shared cases. `LocalServer` is a real server on this machine, for the tests of the real network |
| `Tests/AdtoAdIdTests/` | The tests of `AdtoAdId`, on macOS and on the simulator |
| `Tests/Shared/`, `Tests/Fixtures/` | **Copied from flutter_adto. Do not edit here.** |
| `Tests/BehaviourCases/` | **Copied from flutter_adto. Do not edit here.** What every AdTo SDK must do, as cases. The commit is in `source.txt` |
| `Tests/FlutterState/` | Files that the Flutter SDK wrote, for the test that this SDK goes on from them |
| `HostTests/` | A package that compiles the same files for macOS, through symlinks |
| `TestApp/` | An app for the tests that need the Keychain, the pasteboard or an app bundle. A second app in it, `TestAppAdId`, also has the product `AdtoAdId`, so the two builds show what each product leaves in an app |
| `Example/` | The sample app, with a button for each call. It is not part of the package. Its key is in a file that git ignores, see its README |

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
# The same with -scheme TestAppAdId

# The sample app, without a key
xcodebuild build -project Example/Example.xcodeproj -scheme Example \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/example ONLY_ACTIVE_ARCH=YES \
  SWIFT_TREAT_WARNINGS_AS_ERRORS=YES SWIFT_SUPPRESS_WARNINGS=NO

# A release build for a device, and what is in it
xcodebuild build -project TestApp/TestApp.xcodeproj -scheme TestApp -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/release \
  CODE_SIGNING_ALLOWED=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=YES SWIFT_SUPPRESS_WARNINGS=NO
# The same with -scheme TestAppAdId, into the same folder
tool/check_build.sh build/release/Build/Products/Release-iphoneos
tool/check_api.sh build/release/Build/Products/Release-iphoneos    # --update accepts a change
```

## Rules

- **A shared case that can't pass yet is on the list in `BehaviourCasesTests`,** with what is
  missing. A case that passes has to leave the list, and one that fails without being there is a
  mistake in the SDK, never in the case.
- **Copied files change in flutter_adto first.** Then put the new commit in
  `tool/shared-source.txt` and run `tool/sync_shared.sh`. Use a commit of its `main` branch or a
  release: GitHub also serves commits of forks, so look at that line in a review.
- **Names on the phone never change:** the folder `adto`, the `.adto_*` files and the Keychain
  service `app.adto.sdk` with its entries. All AdTo SDKs use them. A renamed one counts existing
  users as new installs. The mark `ADTO_SDK` in the environment of the process stays too: the
  second SDK in an app finds it and does not start. Two copies of this SDK in one app, linked into
  two frameworks, have the same name, so the mark does not tell them apart.
- **State belongs to the line.** `Core` and what is behind it run on `AdtoLine` only, one command
  after the other, and no command waits. What waits is a job (`Core.start`): it holds no state and
  comes back with `line.run`.
- **A no counts at once.** Every report needs a permit (`Core.permit`), which the transport asks
  again directly before it sends. Until something of its body has left, or for a request without a
  body until the answer, a no still stops it. A job sleeps with `line.sleep` and reads the phone
  with `line.read`: a no ends both, and the job goes on so that it can save how its work ended.
  A no that could not be saved is tried again at each return to the app, and until then no yes
  counts.
- **A choice that can't be read is not "nothing saved".** Collection is off then, and no file
  changes, until the file can be read or the app gives an answer.
- **The app gets every AdTo link, whatever the user said.** Only the reports need consent. A link
  has its number and its time from the moment it arrives. No link waits for a report. After
  the first screen or a yes it can wait 2.5 seconds for the settings, and then four seconds for the
  server's answer about it. An address that is no AdTo link is dropped, with a debug line that does
  not name it. At most 50 links wait for the first screen or the settings: then the oldest one is
  dropped, and `handleUrl` answers nil for it although it is an AdTo link.
- **Links are reported in the order of their arrival.** After a yes the links from before it come
  first, and later ones wait until the account of those is known. Only a link whose account is
  looked up while a newer one comes is reported after it. So events name the link with the highest
  number that the server has not refused, not the one that was reported last.
- **No report names the install of another phone.** A backup brings the SDK's files along, so the
  file of the install is compared with this phone, and one of another phone is dropped. When the
  phone does not tell its date in time, a try to register keeps the file as it is, and only events name
  its id: no claim, no open of a link and no question about the install does. `getAttributionData` without
  a device id and a yes after a no ask the phone again.
- **An answer without `x-request-id` is not from AdTo.** The sign-in page of a Wi-Fi network or a
  gateway says nothing about a link or a batch of events, whatever its status is.
- **Data of a link is never cut.** `createLink` fails when the request is over 1 MB, or when the
  data is nested deeper than 32 levels. Only a number that JSON does not have is left out.
- **A new link names this app** (`package_name` and `platform`), because an account can have several.
  The app itself asks for the link, so this needs no consent and is read after a no too. A bundle ID
  that the server would refuse is left out, so that the link is still made.
- **A saved event stays as it is.** Its line in the file never changes, because another version of
  the SDK can have put keys into it that this one doesn't know.
- **One install has one attempt id.** It is saved before the first request and stays the same in
  every try, also after a request that was not sent: the phone can't always know that. A new id
  would count the install twice. What the server answered is saved after a no too.
- **The pasteboard belongs to the user.** It is read once per launch, and again
  after a no and a yes, until the install is registered,
  never for one that the server lost. What is no AdTo link with a tap or a name is thrown away at
  once. It is cleared only when the server used the link and nothing was copied since the read began.
- **The install waits for no signal without a limit.** What comes later is claimed, for the install
  that the record of the registration names at that moment, never for an id that only
  `getAttributionData` was told. Only an answer with the server's id says that the server has it.
- **By default only a new install sends the Apple Ads token.** The write that starts the first try of one
  sets `asa_owed`, and nothing else does. Without a `collect` list every read needs it, so a phone that had
  the app before sends nothing. The write that says `tracked` settles it.
- **The first conversion value is set at most once for each install.** `apple_ad_reports` in the file of the install is
  `open` only for one that is surely new, by a stricter rule than that of the Apple Ads token (`isSurelyNew`). It becomes
  `called` before iOS is called, and nothing calls after that. A process that ends in between leaves an install without
  reports: a second call could lower a value that something else has set. Only a call that a no surely stopped opens it again.
  The SDK never calls before it has fresh settings, because nobody can take the call back: saved ones can be older than a
  change in the dashboard. Every other word is final.
- **The list of other SDKs (`OtherAdSDK`) has names from their source or binary.** Look there before you add or change one.
  In doubt an SDK belongs in the list: a missing one can lose a value, one too many only leaves an app without reports.
- **`identify` saves the customer, then the event, then the values.** The saved values stop a repeat,
  so they come last: a process that ends in between must not lose the customer or the event. Their
  text is the same in all AdTo SDKs.
- **No value of the app stops an event or the SDK.** What JSON can't hold is left out, and the work
  on data that is too large stops early.
- **The body of a request is made on the line, in the step that signs it** (`ApiCall.body`), so it
  carries the install id and the times of that moment.
- **Logs and errors name nobody:** no link, id, key or value of the app. `diagnostics()` sends nothing.
  Its answer goes to the app alone, so it can name a bundle ID, a URL scheme and a link domain.
  The address of another tool under Apple's keys for ad reports stays in the app: requests, logs and
  `diagnostics()` only say that there is one.
- **No test sleeps.** `Harness.settle` waits until nothing can go on, and `advance` lets time pass.
  A new `Task {}` is not seen by it, so the SDK starts jobs through `JobRunner` only.
- **No test leaves this machine.** The real network is tested against `LocalServer`, not with a
  `URLProtocol`: sign-in headers, redirects, slow answers and closed connections are handled below
  that.
- **Nothing blocks the main thread.** A read that can wait goes through `offMain`; UIKit that needs
  the main thread goes through `onMain`.
- **The phone can answer anything.** A missing or wrong value is nil, never a crash.
- **No advertising id in `AdtoSDK`.** It never links AdSupport or AppTrackingTransparency, and its privacy
  manifest says that nothing is used for tracking. Only the product `AdtoAdId` does both, for the apps that add
  it. `AdtoSDK` knows the id only as the answer of `AdtoConfig.advertisingIdProvider`. It asks for it once per
  try to register the install, with the time limit of the other reads, and an error is no id. A blank id or one
  of zeros is never sent, whoever provides it.
- **The question about tracking is asked only when iOS can show it.** Without `NSUserTrackingUsageDescription`
  iOS ends the app, so `requestTracking` looks for that text first. Then it waits until the app is active. Two calls at
  once ask once, and one that is cancelled takes nothing from the other.
- What the SDK reads must be in the privacy manifest. The one in `AdtoShared` is the same in all AdTo SDKs. What only
  this SDK does is in the one of `AdtoSDK`.
- The version is in `Sources/AdtoSDK/SDKVersion.swift` only. `CHANGELOG.md` has an entry for it.
  [RELEASING.md](RELEASING.md) says how a version is published.
- A bug fix starts with a test that fails without it.
- Comments and test names say what and why in words, without ticket or plan numbers.

Commit messages start with `feat:`, `fix:`, `docs:`, `test:`, `ci:` or `chore:`.

Your contribution is licensed under the [MIT License](LICENSE).
