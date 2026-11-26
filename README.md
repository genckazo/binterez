# Binterez

One-click moodboards from Pinterest, for macOS.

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

Works in Chrome, Brave, Arc, Edge, Helium, Vivaldi and other Chromium browsers.

1. Move the `Binterez Extension` folder somewhere it can stay, such as Documents. The browser loads it from there.
2. Open `chrome://extensions` and turn on **Developer mode**.
3. Click **Load unpacked** and choose the `Binterez Extension` folder.
4. Reload any Pinterest tabs that are already open.

## Using it

| Where | How |
| --- | --- |
| Pinterest | Hover a pin and press **S**, or click the **Slap** button on it |
| Any website | Right-click an image → **Slap to Binterez** |
| Safari, Firefox, or no extension | Drag images into the window, paste with ⌘V, or copy an image and press ⌃⌥V from anywhere |
| Anywhere | ⌃⌥B shows or hides the board |

Binterez has to be running for slaps to land. They go to whichever board is selected.

On the board:

- Drag to move, drag the corner knob to resize, scroll or pinch to pan and zoom.
- **Tidy** snaps everything back into a grid, **Fit** shows the whole board, **Keep on Top** floats the window over your browser, and **Export** saves a PNG.
- Double-click an image to open the page it came from. Right-click to copy or delete it.
- Boards live in the sidebar. Right-click one to rename or delete it.

## How it works

The app listens on `127.0.0.1:47821`, reachable only from your own Mac. The extension posts the image link of the pin under your cursor to it, and the app downloads the original-size file. Requests from ordinary web pages are rejected. Boards and images are stored in `~/Library/Application Support/Binterez`.

## Build from source

Needs Xcode or the Swift toolchain.

```bash
./build.sh            # Binterez.app for this Mac
./build.sh release    # universal app + dist/Binterez-<version>.zip
```

Not affiliated with Pinterest.
