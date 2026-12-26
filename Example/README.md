# AdTo sample for iOS

One screen with a button for each call of the SDK, and a list of what came back: the answer about the
install, the links that opened the app and where they lead, and errors, each with its time (UTC). It talks
to the live AdTo server, so use a test environment key. The sample needs iOS 17; the SDK needs iOS 15.

## Run it

1. In the dashboard, on the Apps page, add an app with the bundle ID `app.adto.sdktest` and the
   URL scheme `adtosdktest`, or use an app that you have.
2. From the root of the repository, copy the local settings and fill them in. Git ignores the copy.
   **Never commit a key.**

   ```sh
   cp Example/Local.xcconfig.example Example/Local.xcconfig
   ```

   | Setting | What it is |
   |---|---|
   | `ADTO_SDK_KEY` | An SDK key (`adto_pub_…`) from Settings → Developers → SDK keys. Never the account key. |
   | `ADTO_LINK_HOST` | The host of your links, as the dashboard shows it and without `https://`. |
   | `ADTO_ENVIRONMENT` | `test` or `live`, whichever the key is of. |
   | `DEVELOPMENT_TEAM` | The ID of your Apple team, for a real iPhone. |
   | `PRODUCT_BUNDLE_IDENTIFIER`, `ADTO_URL_SCHEME` | Only for another app than the one above. |

3. Open `Example/Example.xcodeproj` in Xcode 26 or later and run it.

**On a real iPhone** you need a paid Apple Developer membership, because the app asks for Associated
Domains, and a bundle ID of your own, because Apple gives each one to a single team. Set both in the
local settings, and save the same bundle ID and team ID in the dashboard.

Without a key the app says so and does not start the SDK. Collection is on at first, as it is by
default in the SDK, and the switch turns it off.

## Links

- **With the URL scheme**, also on a simulator: open
  `adtosdktest://products/42?adto_l=<username>/<slug>` in Safari.
- **With https** the app needs `DEVELOPMENT_TEAM`, and the dashboard the same team ID. Then
  `https://<ADTO_LINK_HOST>/.well-known/apple-app-site-association` names the app. Tap the link in
  Notes or Messages: one that is typed into Safari does not open an app.
- **A new install:** delete the app, tap a link in Safari, install the app again and open it. The list
  then says whether the install was matched, and how.

`Create link` needs a key that may create links. `Referral link` works with any SDK key.
