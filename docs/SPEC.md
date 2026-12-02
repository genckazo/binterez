# Binterez shared contracts

A pair of contracts keep the Mac app, the iPhone app and the browser extensions compatible:
the **library folder** (how boards are stored and synced) and the **slap API** (how
extensions talk to the Mac app). The Mac app uses a separate ingestion API for store publishing.

## 1. Library folder

A library is a plain folder. Sync works by putting that folder somewhere that syncs
(iCloud Drive); each app reads and writes the same files.

```
<library>/
  boards/<BOARD-UUID>.json   one file per board
  images/<file>              image and video files, never modified after creation
```

Rules:

- Board files are written atomically (write temp, then rename).
- A writer sets `modified` to the current time. When a board file changes on disk, an
  app reloads it if its `modified` is newer than the copy in memory (last writer wins,
  per board).
- Deleting a board deletes its file. Media files are garbage-collected only when no
  board references them **and** they are more than 24 hours old.
- Media file names are `<UUID>.<ext>`. Never reuse a name.
- Which board is "current" is per-device state and is not stored in the library.
- Readers must tolerate missing optional fields and ignore unknown fields.

### Board file

```json
{
  "version": 2,
  "id": "6F1C…",              // UUID string, equals the file name
  "name": "Moodboard",
  "sort": 1.0,                // boards are listed by ascending sort
  "modified": 1795680000.0,   // seconds since 1970
  "background": "#F2F1ED",    // optional; absent = app default for light/dark
  "cornerRadius": 6,          // optional, default 6, applies to image/video items
  "gap": 14,                  // optional, default 14, spacing used by Tidy / auto-placement
  "storeEnabled": true,      // optional; absent = do not publish this board unless global auto-sync is on
  "items": [ … ]              // array order is z-order, first = back
}
```

### Item

Common fields:

| Field | Type | Notes |
| --- | --- | --- |
| `id` | UUID string | |
| `kind` | `"image"`, `"video"`, `"note"`, `"swatch"`, `"frame"` | absent = `"image"` |
| `x`, `y`, `w`, `h` | number | board points, y grows downward; the **unrotated** rectangle |
| `rotation` | number | degrees clockwise about the rect centre; absent = 0 |
| `tags` | [string] | optional, lowercase |
| `title` | string | optional image or video pin title |
| `storeLinks` | object | optional image or video result; see ingestion response below |

Per kind:

- **image** — `file` (name in `images/`), optional `source` (page URL it came from),
  optional `flipH` / `flipV` (bool), optional `crop` `{x,y,w,h}` normalised 0–1 in the
  upright source image with origin top-left. The item's `w/h` matches the aspect of the
  cropped region. Animated GIFs are images whose file is a `.gif`.
- **video** — `file` (mp4/mov in `images/`), optional `poster` (image file name in
  `images/`), optional `source`. Plays muted and looped.
- **note** — `text`, optional `fontSize` (default 16), optional `color` (`#RRGGBB`
  background; absent = plain text label with no background).
- **swatch** — `color` (`#RRGGBB`). Drawn as a colour chip with its hex code.
- **frame** — `text` (title), optional `color`. A labelled region drawn behind other
  items for grouping.

Auto-placement of new items ("masonry"): 4 columns of width 280 with the board's `gap`
between them; a new item goes at the bottom of the shortest column, at width 280 and
height by aspect ratio.

## 2. Slap API (Mac app, loopback only)

Base: `http://127.0.0.1:47821`. JSON in, JSON out. Requests carrying an `Origin` header
are accepted only from `chrome-extension://`, `moz-extension://` or
`safari-web-extension://`; anything else gets `403`.

### `GET /ping`

```json
{ "ok": true, "version": "2.0",
  "board": "Moodboard",                      // current board name
  "current": "6F1C…",                        // current board id
  "boards": [ { "id": "6F1C…", "name": "Moodboard" }, … ] }   // sidebar order
```

### `POST /slap`

```json
{ "url": "https://i.pinimg.com/236x/…jpg",   // required: image URL (or poster for a video)
  "page": "https://www.pinterest.com/pin/1/", // optional: source page
  "title": "Oak side table",                 // optional: pin title or image label
  "board": "6F1C…",                           // optional: board id; absent = current board
  "video": "https://v1.pinimg.com/videos/…mp4" } // optional: if it downloads as a playable
                                               // video the item is a video, else the image
```

Response: `{ "ok": true, "board": "Moodboard" }` or `{ "ok": false, "error": "…" }`
(HTTP 4xx/5xx). The app upgrades `i.pinimg.com` thumbnails to the original-size file
itself. One request per item; for bulk slaps the client sends requests sequentially.

## 3. Store ingestion API

`POST /api/ingest/pin` with `Content-Type: application/json`, relative to the base URL in **Settings → Store** (default: `http://localhost:3000`).

```json
{
  "pinId": "6F1C…",
  "title": "Oak side table",
  "sourceUrl": "https://www.pinterest.com/pin/1/",
  "image": { "fileName": "7A2D….jpg", "contentType": "image/jpeg", "dataBase64": "…" },
  "board": { "id": "8B3E…", "name": "Furniture", "storeEnabled": true }
}
```

`sourceUrl` is omitted for pins without a web source. Video pins send their poster image. When no title or filename is available, the title is `Untitled Pin`.

Successful response (HTTP 2xx):

```json
{
  "cheapestSupplierUrl": "https://supplier.example/listing/1",
  "storefrontProductUrl": "https://store.example/product/1"
}
```

Both response fields must be absolute HTTP(S) URLs. Errors are logged without blocking the local pin save.
