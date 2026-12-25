# Sample app

One screen with a button for each call of the SDK, and a list of what came back: the answer about the
install, the links that opened the app and where they lead, and errors, each with its time (UTC).

## Run it

1. In the dashboard, on the Apps page, register an app with the bundle ID `app.adto.sdktest` and the
   URL scheme `adtosdktest`, or use an app that you have.
2. Copy the local settings and fill them in. Git ignores the copy.

   ```sh
   cp Example/Local.xcconfig.example Example/Local.xcconfig
   ```

   | Setting | What it is |
   |---|---|
   | `ADTO_SDK_KEY` | An SDK key (`adto_pub_…`) from Settings, SDK keys. Never the account key. |
   | `ADTO_LINK_HOST` | The host of your links, as the dashboard shows it and without `https://`. |
   | `ADTO_ENVIRONMENT` | `test` or `live`, whichever the key is of. |
   | `DEVELOPMENT_TEAM` | The ID of your Apple team, for a real iPhone. |
   | `PRODUCT_BUNDLE_IDENTIFIER`, `ADTO_URL_SCHEME` | Only for another app than the one above. |

3. Open `Example/Example.xcodeproj` in Xcode 26 or later and run it.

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

Creating links needs a key with that right, which is off by default.
