# Binterez for iPhone

The iPhone companion to the Mac app. It reads and writes the same library folder
(`docs/SPEC.md`, section 1), so a library kept in iCloud Drive shows up on both.

- **Share → Binterez** from the Pinterest app or Safari drops the pin's image on a board.
- Boards list, free-form canvas (pan, pinch, move, resize, tidy), notes, photos, paste, add from link.
- No account, no server, no third-party code.

## Open and run

1. Open `ios/Binterez.xcodeproj` in Xcode (16 or newer).
2. Pick the **Binterez** scheme and an iPhone simulator, press Run. The simulator needs no signing.

From the command line:

```sh
cd ios
xcodebuild -project Binterez.xcodeproj -scheme Binterez \
  -destination 'platform=iOS Simulator,name=iPhone 17' build
xcodebuild -project Binterez.xcodeproj -scheme Binterez \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
```

Adding `CODE_SIGNING_ALLOWED=NO` also builds, but that build has no App Group, so the
share extension shows "isn't set up for sharing" and the app's Settings say
"Share extension: Unavailable". Leave signing on (the simulator signs locally, no account needed).

## Run on your own iPhone

1. Xcode → Settings → Accounts: add your Apple ID (a free one works).
2. In the project, select the **Binterez** target → Signing & Capabilities → choose your **Team**.
   Do the same for the **BinterezShare** target. Both must use the same team.
3. If Xcode says the bundle identifier or the app group is not available (identifiers are
   unique across all developers), change them to something of your own:
   - `PRODUCT_BUNDLE_IDENTIFIER` of the app, e.g. `com.yourname.binterez`
   - `PRODUCT_BUNDLE_IDENTIFIER` of the extension: the app's id plus `.share`
   - the project-level build setting `APP_GROUP_ID`, e.g. `group.com.yourname.binterez`
     (the entitlements and the code read this setting, nothing else needs editing)
4. Plug in the iPhone, select it as the run destination, press Run.
5. The first time: on the iPhone, Settings → General → VPN & Device Management → trust your
   developer certificate. On iOS 16+, also turn on Settings → Privacy & Security → Developer Mode.

### Limits of a free Apple ID

- An app installed with a free account **stops opening after 7 days**. Plug the phone in and
  press Run again to renew it; boards are kept (and are safe anyway if the library is in iCloud Drive).
- A free account can only install on your own devices from Xcode. Giving the app to friends
  through **TestFlight or the App Store needs the paid Apple Developer Program** (99 USD a year).
  A friend with a Mac can also build it with their own free account, following the steps above.

Sync does **not** need the paid program: the app has no iCloud entitlement. You pick the
library folder with the system folder picker and the app keeps a security-scoped bookmark to it.

## Sync with the Mac

1. Mac: Binterez → Settings → Library → iCloud Drive (creates a `Binterez` folder in iCloud Drive).
2. iPhone: gear → Choose Library Folder… → iCloud Drive → open the same `Binterez` folder → Open.
3. The app offers to copy the boards that were on the iPhone into that folder.

Without a chosen folder the library is `Documents/Binterez` inside the app, visible in the
Files app under On My iPhone → Binterez.

## How it is put together

| Path | What |
| --- | --- |
| `Shared/Model.swift` | Board and item format, masonry placement, geometry. Unknown JSON fields are kept on rewrite. |
| `Shared/Importer.swift` | Image download, Pinterest thumbnail upgrade, finding a page's main image. |
| `Shared/Inbox.swift` | App Group hand-off between the share extension and the app. |
| `App/Library.swift` | Library folder access (NSFileCoordinator, file presenter, iCloud downloads), the store, image cache. |
| `App/Canvas.swift` | The board: drawing every item kind, gestures, adding. |
| `App/Views.swift` | App entry, boards list, Settings, Help. |
| `ShareExtension/ShareViewController.swift` | Share → Binterez. |
| `Tests/ModelTests.swift` | Unit tests for the shared code. |
| `Config/` | Info.plists and entitlements. |
| `scripts/make-icon.swift` | Rebuilds the app icon from `../scripts/icon.swift`. |

The share extension never opens the library. It writes the image and a small JSON sidecar
into `Inbox/` in the App Group container; the app moves them onto the board when it next
becomes active.

The project uses file-system-synchronized folders: a new Swift file dropped into `App/`,
`Shared/`, `ShareExtension/` or `Tests/` is part of the build without editing the project.
`Shared/` is compiled into the app, the extension and the tests.
