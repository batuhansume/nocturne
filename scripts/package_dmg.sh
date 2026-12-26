#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

# Use Xcode.app automatically if active xcode-select points to CommandLineTools
if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

APP_NAME="NOCTURNE"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "NOCTURNE/Info.plist")
DIST_DIR="$ROOT_DIR/dist"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/Build/Products/Release/${APP_NAME}.app"
DMG_STAGING="$DIST_DIR/dmg-staging"
DMG_RW="$DIST_DIR/${APP_NAME}-${VERSION}-rw.dmg"
DMG_FINAL="$DIST_DIR/${APP_NAME}-${VERSION}.dmg"
ZIP_FINAL="$DIST_DIR/${APP_NAME}-${VERSION}.zip"
SHA_FILE="$DIST_DIR/SHA256SUMS.txt"

SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

echo "==> Building ${APP_NAME} v${VERSION} (Universal: arm64 + x86_64)..."
rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"

xcodebuild \
    -project "${APP_NAME}.xcodeproj" \
    -scheme "${APP_NAME}" \
    -configuration Release \
    -destination "generic/platform=macOS" \
    -derivedDataPath "$BUILD_DIR" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
    clean build > "$DIST_DIR/build.log" 2>&1 || { tail -n 60 "$DIST_DIR/build.log"; exit 1; }
rm -f "$DIST_DIR/build.log"

if [ ! -d "$APP_BUNDLE" ]; then
    echo "ERROR: Built app bundle not found at $APP_BUNDLE"
    exit 1
fi

echo "==> Verifying Universal architectures & code signature..."
lipo -info "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
codesign --verify --deep --strict --verbose=1 "$APP_BUNDLE"

echo "==> Creating distributable ZIP archive (for GitHub self-updater)..."
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_FINAL"

echo "==> Generating Retina Liquid Glass DMG background..."
BG_1X="$DIST_DIR/dmg_bg_1x.png"
BG_2X="$DIST_DIR/dmg_bg_2x.png"
BG_PNG="$DIST_DIR/background.png"
swift "$SCRIPT_DIR/generate_dmg_bg.swift" "$BG_1X" "$BG_2X"
# Tag 2x PNG as 144 DPI so macOS Finder renders razor-sharp 660x420pt Retina artwork
sips -s dpiHeight 144 -s dpiWidth 144 "$BG_2X" --out "$BG_PNG" >/dev/null
rm -f "$BG_1X" "$BG_2X"

echo "==> Creating drag-and-drop DMG installer..."
rm -rf "$DMG_STAGING" "$DMG_RW" "$DMG_FINAL"
mkdir -p "$DMG_STAGING/.background"
/usr/bin/ditto "$APP_BUNDLE" "$DMG_STAGING/${APP_NAME}.app"
ln -s /Applications "$DMG_STAGING/Applications"
cp "$BG_PNG" "$DMG_STAGING/.background/background.png"
rm -f "$BG_PNG"

# Create read-write DMG with generous headroom (-size 40m) so Finder can flush .DS_Store cleanly
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$DMG_STAGING" \
    -ov \
    -format UDRW \
    -fs HFS+ \
    -size 40m \
    "$DMG_RW" >/dev/null

# Detach any previously mounted NOCTURNE volumes so Finder never reuses a stale window
for oldVol in /Volumes/"${APP_NAME}"*; do
    if [ -d "$oldVol" ]; then
        hdiutil detach "$oldVol" -force -quiet || true
    fi
done

ATTACH_OUT=$(hdiutil attach -readwrite -noverify "$DMG_RW")
DEVICE=$(echo "$ATTACH_OUT" | awk '/\/Volumes\// {print $1; exit}')
VOL_PATH=$(echo "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')

if [ -n "${VOL_PATH:-}" ] && [ -d "$VOL_PATH" ]; then
    # Set custom volume icon from NOCTURNE.app
    if [ -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ]; then
        cp "$APP_BUNDLE/Contents/Resources/AppIcon.icns" "$VOL_PATH/.VolumeIcon.icns"
        /usr/bin/SetFile -c icnC "$VOL_PATH/.VolumeIcon.icns" 2>/dev/null || true
        /usr/bin/SetFile -a C "$VOL_PATH" 2>/dev/null || true
    fi

    # Configure sleek Finder drag-and-drop layout with Retina Liquid Glass background
    if pgrep -x Finder >/dev/null 2>&1; then
        osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "${APP_NAME}"
        open
        delay 1
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {320, 200, 980, 648}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set text size of viewOptions to 13
        set shows item info of viewOptions to false
        set background picture of viewOptions to file ".background:background.png"
        set position of item "${APP_NAME}.app" of container window to {185, 208}
        set position of item "Applications" of container window to {475, 208}
        try
            set position of item ".background" of container window to {1400, 1400}
        end try
        try
            set position of item ".fseventsd" of container window to {1550, 1400}
        end try
        try
            set position of item ".VolumeIcon.icns" of container window to {1700, 1400}
        end try
        update without registering applications
        delay 2
    end tell
end tell
APPLESCRIPT
    fi

    sync
    sleep 2
    hdiutil detach "$DEVICE" -quiet || hdiutil detach "$DEVICE" -force -quiet
fi

# Convert to compressed read-only UDZO DMG for distribution
hdiutil convert "$DMG_RW" -format UDZO -imagekey zlib-level=9 -o "$DMG_FINAL" >/dev/null
rm -rf "$DMG_RW" "$DMG_STAGING"

# Optional: Sign DMG if a Developer ID identity was supplied
if [ "$SIGN_IDENTITY" != "-" ]; then
    codesign --force --sign "$SIGN_IDENTITY" "$DMG_FINAL"
fi

echo "==> Generating SHA-256 checksums..."
(
    cd "$DIST_DIR"
    shasum -a 256 "$(basename "$DMG_FINAL")" "$(basename "$ZIP_FINAL")" > "$SHA_FILE"
)

echo ""
echo "Distribution package ready in: $DIST_DIR"
ls -lh "$DIST_DIR"
echo ""
cat "$SHA_FILE"

