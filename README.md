# Binterez

One-click moodboards from Pinterest, for macOS — with an iPhone companion.

Hover a pin, press **S**, and it lands on your board at full resolution. Binterez is a small native Mac app that holds your boards, plus a browser extension that adds a **Slap** button to Pinterest.

## Download

Get the latest zip from [Releases](../../releases/latest). It needs macOS 13 or newer and runs on Apple silicon and Intel Macs.

### 1. Install the app

Drag `Binterez.app` into Applications and open it.

macOS refuses the first time, because the app isn't signed with a paid Apple developer certificate. To allow it, open **System Settings → Privacy & Security**, scroll down, click **Open Anyway** next to the Binterez message, then open the app again. Or run this in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Binterez.app
```

### 2. Add the browser extension

**Chrome, Brave, Arc, Edge, Helium, Vivaldi**

1. Move the `Binterez Extension (Chrome, Brave, Arc, Edge)` folder somewhere it can stay, such as Documents.
2. Open `chrome://extensions` and turn on **Developer mode**.
3. Click **Load unpacked** and choose that folder.
4. Reload any Pinterest tabs that are already open.

**Firefox** — open `about:debugging#/runtime/this-firefox`, click **Load Temporary Add-on**, and pick `manifest.json` inside the `Binterez Extension (Firefox)` folder. Firefox forgets temporary add-ons when it quits.

**Safari** — build it from source with `scripts/build-extensions.sh --safari` (needs Xcode), open the resulting app once, then in Safari turn on **Settings → Developer → Allow unsigned extensions** and enable the extension.

## Slapping

| Where | How |
| --- | --- |
| Pinterest | Hover a pin and press **S**, or click **Slap** |
| Pinterest, to a chosen board | Press **1–9**, or use the arrow next to Slap |
| A whole Pinterest board or search | **Slap all** (bottom right of the page) |
| Any website | Right-click an image → **Slap to Binterez** |
| Anywhere on your Mac | ⌃⌥X slaps a screenshot region, ⌃⌥V slaps the clipboard |
| No extension | Drag images into the window or paste with ⌘V |

⌃⌥B shows or hides the board from anywhere. All three global shortcuts can be changed in **Settings → Shortcuts**. Binterez keeps running in the menu bar after you close its window, so slaps always land.

## On the board

- **Move and select** — drag items, shift-click or drag a box to select several, arrow keys to nudge. Edges snap to other items (hold ⌘ to turn that off). Scroll or pinch to pan and zoom; hold Space and drag to pan.
- **Undo** — ⌘Z and ⇧⌘Z cover every change, including Tidy and delete.
- **Text and sections** — `T` adds a label, `N` a sticky note, `F` a section (around the selection, if there is one). Dragging a section carries what's inside it.
- **Pictures** — `C` crops (drag the corner to trim, drag the picture to reposition, Return to finish), `R` rotates 90°, `[` and `]` tilt by 5°, `H` and `V` flip. Animated GIFs play; video pins play muted on a loop.
- **Palette** — pulls five colours out of the selected pictures (or the whole board) as swatches with hex codes. Double-click a swatch to copy its code.
- **Tags and search** — ⌘T tags the selection; the search field dims everything that doesn't match a tag, note or source.
- **Board style** — background colour, corner rounding and spacing per board.
- **Export** — PNG, JPEG or PDF; fitted to the board or 16:9, square, 9:16 and A4; optional transparent background; or copy the board straight to the clipboard.
- **Share a board** — **Share Board File…** packs one board into a `.binterez` file a friend can import.

## Store publishing

To auto-publish from the Mac, right-click a board in the sidebar and choose **Enable Store Publishing**, or enable **Settings → Store → Auto-sync new pins on all boards**. No boards publish by default. The same settings tab lets you pause publishing or change the store base URL (default: `http://localhost:3000`; use HTTPS for a remote store).

New image pins and video posters are sent with their title, source URL (if available), and board details. The pin is saved locally even if publishing fails. Once publishing succeeds, right-click the pin to open its cheapest supplier or live storefront product. See the [ingestion contract](docs/SPEC.md#3-store-ingestion-api) for the request and response.

## Sync and the iPhone app

Boards are plain files in a folder. To sync them, open **Settings → Library** on the Mac and choose **In iCloud Drive**; do the same on another Mac, or choose the same `Binterez` folder in the iPhone app.

The iPhone app lives in [`ios/`](ios/) and is built with Xcode — see [`ios/README.md`](ios/README.md). It shows and edits the same boards and adds a **Slap to Binterez** entry to the share sheet, so you can send pins straight from the Pinterest app. With a free Apple ID you can install it on your own phone for 7 days at a time; sharing it with friends through TestFlight needs the paid Apple Developer Program.

## How it works

The Mac app listens on `127.0.0.1:47821`, reachable only from your own Mac. The extension posts the image link of the pin under your cursor to it, and the app downloads the original-size file. Requests from ordinary web pages are rejected. The file format and the local API are described in [`docs/SPEC.md`](docs/SPEC.md).

## Build from source

Needs Xcode or the Swift toolchain.

```bash
./build.sh            # Binterez.app for this Mac
./build.sh release    # universal app + extensions + dist/Binterez-<version>.zip
```

With a paid Apple Developer ID, `SIGN_ID` and `NOTARY_PROFILE` make `./build.sh release` sign and notarize the app so friends don't see the "Open Anyway" step.

Not affiliated with Pinterest.
