#!/bin/bash
# Builds the browser extensions from the single shared source in extension/.
#
#   dist/extensions/chromium/             load unpacked in Chrome, Edge, Brave, Arc…
#   dist/extensions/firefox/              load temporarily in Firefox (about:debugging)
#   dist/extensions/binterez-firefox.xpi  the same, zipped (also copied as .zip)
#
#   dist/extensions/safari/Binterez Safari.app   only with --safari (needs Xcode)
#
# The Safari wrapper project in safari/ references the files in extension/ directly.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/extension"
OUT="$ROOT/dist/extensions"

command -v python3 >/dev/null || { echo "python3 is needed to write the Firefox manifest" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT/chromium" "$OUT/firefox"

copy_shared() {
  cp "$SRC/background.js" "$SRC/content.js" "$SRC/content.css" "$1/"
  cp -R "$SRC/icons" "$1/icons"
}

# Chromium: the source as it is (Manifest V3, service worker).
copy_shared "$OUT/chromium"
cp "$SRC/manifest.json" "$OUT/chromium/manifest.json"

# Firefox: same scripts, Manifest V2. MV2 grants the Pinterest and 127.0.0.1 access at
# install time; Firefox MV3 would make them opt-in and upgrades http:// fetches to https://.
copy_shared "$OUT/firefox"
python3 - "$SRC/manifest.json" "$OUT/firefox/manifest.json" <<'PY'
import json, sys

source, target = sys.argv[1], sys.argv[2]
with open(source, encoding="utf-8") as handle:
    manifest = json.load(handle)

manifest["manifest_version"] = 2
manifest["permissions"] = manifest.get("permissions", []) + manifest.pop("host_permissions", [])
manifest["background"] = {"scripts": [manifest["background"]["service_worker"]], "persistent": False}
manifest["browser_action"] = manifest.pop("action")
manifest["browser_specific_settings"] = {
    "gecko": {
        "id": "slap@binterez.local",
        "strict_min_version": "142.0",
        "data_collection_permissions": {"required": ["none"]},
    }
}

with open(target, "w", encoding="utf-8") as handle:
    json.dump(manifest, handle, indent=2, ensure_ascii=False)
    handle.write("\n")
PY

(cd "$OUT/firefox" && zip -qr -X "$OUT/binterez-firefox.xpi" .)
cp "$OUT/binterez-firefox.xpi" "$OUT/binterez-firefox.zip"

if [[ "${1:-}" == "--safari" ]]; then
  DERIVED="$ROOT/.build/safari-extension"
  xcodebuild -project "$ROOT/safari/Binterez Safari/Binterez Safari.xcodeproj" -scheme "Binterez Safari" \
    -configuration Release -derivedDataPath "$DERIVED" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build -quiet
  mkdir -p "$OUT/safari"
  cp -R "$DERIVED/Build/Products/Release/Binterez Safari.app" "$OUT/safari/"
  echo "Built Safari app: $OUT/safari/Binterez Safari.app"
fi

echo "Built:"
echo "  $OUT/chromium/"
echo "  $OUT/firefox/"
echo "  $OUT/binterez-firefox.xpi"
