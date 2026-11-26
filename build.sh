#!/bin/bash
# ./build.sh          builds Binterez.app for this Mac
# ./build.sh release  builds a universal (Apple silicon + Intel) app and dist/Binterez-<version>.zip
set -euo pipefail
cd "$(dirname "$0")"

VERSION="1.0"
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
codesign --force --sign - "$APP" >/dev/null 2>&1
echo "Built $(pwd)/$APP"

if [ "$MODE" = "release" ]; then
    STAGE="dist/Binterez-$VERSION"
    rm -rf dist
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    cp -R extension "$STAGE/Binterez Extension"
    cp INSTALL.txt "$STAGE/READ ME FIRST.txt"
    ditto -c -k --norsrc --noextattr --keepParent "$STAGE" "dist/Binterez-$VERSION.zip"
    echo "Packed $(pwd)/dist/Binterez-$VERSION.zip"
fi
