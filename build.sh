#!/bin/bash
# ./build.sh          builds Binterez.app for this Mac
# ./build.sh release  builds a universal (Apple silicon + Intel) app and dist/Binterez-<version>.zip
set -euo pipefail
cd "$(dirname "$0")"

VERSION="2.0"
MODE="${1:-}"

FLAGS=(-c release)
[ "$MODE" = "release" ] && FLAGS+=(--arch arm64 --arch x86_64)
swift build "${FLAGS[@]}"
BINARY="$(swift build "${FLAGS[@]}" --show-bin-path)/Binterez"

APP="Binterez.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/Binterez"
[ -f scripts/AppIcon.icns ] && cp scripts/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Binterez</string>
    <key>CFBundleDisplayName</key><string>Binterez</string>
    <key>CFBundleIdentifier</key><string>local.binterez.app</string>
    <key>CFBundleExecutable</key><string>Binterez</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>__VERSION__</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

sed -i '' "s/__VERSION__/$VERSION/" "$APP/Contents/Info.plist"
# Ad-hoc signed by default. With a paid Apple Developer ID, set
#   SIGN_ID="Developer ID Application: Your Name (TEAMID)"
# and, to notarize the release zip, NOTARY_PROFILE=<name saved with `xcrun notarytool store-credentials`>.
if [ -n "${SIGN_ID:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
else
    codesign --force --sign - "$APP" >/dev/null 2>&1
fi
echo "Built $(pwd)/$APP"

if [ "$MODE" = "release" ]; then
    STAGE="dist/Binterez-$VERSION"
    rm -rf dist
    scripts/build-extensions.sh >/dev/null
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    cp -R dist/extensions/chromium "$STAGE/Binterez Extension (Chrome, Brave, Arc, Edge)"
    cp -R dist/extensions/firefox "$STAGE/Binterez Extension (Firefox)"
    cp INSTALL.txt "$STAGE/READ ME FIRST.txt"
    ZIP="dist/Binterez-$VERSION.zip"
    if [ -n "${SIGN_ID:-}" ] && [ -n "${NOTARY_PROFILE:-}" ]; then
        ditto -c -k --norsrc --noextattr --keepParent "$STAGE/$APP" dist/notarize.zip
        xcrun notarytool submit dist/notarize.zip --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$STAGE/$APP"
        rm dist/notarize.zip
    fi
    ditto -c -k --norsrc --noextattr --keepParent "$STAGE" "$ZIP"
    echo "Packed $(pwd)/$ZIP"
fi
