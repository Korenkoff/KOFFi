#!/bin/zsh
set -e
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"

APP="KOFFi.app"

pkill -x KOFFi 2>/dev/null || true
./build_app.sh "$@"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
mkdir -p dist
DMG_NAME="dist/KOFFi-${VERSION}-arm64.dmg"

rm -f "$DMG_NAME"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
cp -R "$APP" "$STAGE_DIR/"

build_with_hdiutil() {
    ln -s /Applications "$STAGE_DIR/Applications"
    hdiutil create -volname "KOFFi" -srcfolder "$STAGE_DIR" -ov -format UDZO -imagekey zlib-level=9 "$DMG_NAME"
}

if command -v create-dmg >/dev/null 2>&1; then
    ICON_ARGS=()
    [ -f "$APP/Contents/Resources/AppIcon.icns" ] && ICON_ARGS=(--volicon "$APP/Contents/Resources/AppIcon.icns")
    create-dmg \
        --volname "KOFFi" "${ICON_ARGS[@]}" \
        --window-pos 200 120 --window-size 560 360 --icon-size 110 \
        --icon "KOFFi.app" 150 165 --hide-extension "KOFFi.app" --app-drop-link 410 165 \
        --no-internet-enable "$DMG_NAME" "$STAGE_DIR" || { rm -f "$DMG_NAME"; build_with_hdiutil; }
else
    build_with_hdiutil
fi

echo "Готово: $(pwd)/$DMG_NAME ($(du -h "$DMG_NAME" | awk '{print $1}'))"
