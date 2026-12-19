#!/bin/zsh
set -e
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"

OFFLINE=0
if [ "$1" = "--offline" ]; then
    OFFLINE=1
fi

APP_VERSION="$(tr -d '[:space:]' < VERSION 2>/dev/null || echo "2.27")"
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
swift build -c release --arch arm64
BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/KOFFi"

APP="KOFFi.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Catalog" "$APP/Contents/Helpers/lib" "Resources/Catalog"
cp "$BIN_PATH" "$APP/Contents/MacOS/KOFFi"

# Swift 6.4 swiftbuild может записать sdk = minos (14.0) в LC_BUILD_VERSION,
# из-за чего macOS 26+ включает compatibility mode без Liquid Glass chrome.
# Сохраняем совместимость с macOS 14.0 (minos 14.0), но проставляем реальный SDK.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
if [ -n "$SDK_VERSION" ] && command -v vtool >/dev/null 2>&1; then
    vtool -set-build-version macos 14.0 "$SDK_VERSION" -replace -output "$APP/Contents/MacOS/KOFFi" "$APP/Contents/MacOS/KOFFi"
fi

# 1. Вшиваем автономные ARM64-движки (ipatool и zsign) + их .dylib внутрь KOFFi.app
bundle_helper() {
    local name="$1"
    local src="$(command -v "$name" 2>/dev/null || true)"
    if [ -z "$src" ]; then
        echo "Внимание: $name не найден, пропущен"
        return 0
    fi
    local real_src="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$src")"
    cp "$real_src" "$APP/Contents/Helpers/$name"
    chmod 755 "$APP/Contents/Helpers/$name"
    echo "Вшит движок: $name"
}

bundle_helper "ipatool"
bundle_helper "zsign"

# Рекурсивно собираем все не-системные .dylib для вшитых движков и переписываем пути на @loader_path
python3 - << 'PY'
import os, shutil, subprocess
from pathlib import Path

helpers_dir = Path("KOFFi.app/Contents/Helpers")
lib_dir = helpers_dir / "lib"
lib_dir.mkdir(exist_ok=True)

def otool_deps(path: Path):
    out = subprocess.check_output(["otool", "-L", str(path)], text=True)
    deps = []
    for line in out.splitlines()[1:]:
        dep = line.strip().split(" (")[0]
        if dep.startswith("/opt/homebrew/") or dep.startswith("/usr/local/"):
            deps.append(dep)
    return deps

seen = set()
queue = []

for bin_path in [helpers_dir / "ipatool", helpers_dir / "zsign"]:
    if not bin_path.exists():
        continue
    for dep in otool_deps(bin_path):
        name = os.path.basename(dep)
        dest = lib_dir / name
        if name not in seen:
            seen.add(name)
            shutil.copy2(os.path.realpath(dep), dest)
            os.chmod(dest, 0o755)
            queue.append(dest)
        subprocess.run(["install_name_tool", "-change", dep, f"@loader_path/lib/{name}", str(bin_path)], check=True)

while queue:
    cur = queue.pop(0)
    subprocess.run(["install_name_tool", "-id", f"@loader_path/{cur.name}", str(cur)], check=True)
    for dep in otool_deps(cur):
        name = os.path.basename(dep)
        dest = lib_dir / name
        if name not in seen:
            seen.add(name)
            shutil.copy2(os.path.realpath(dep), dest)
            os.chmod(dest, 0o755)
            queue.append(dest)
        subprocess.run(["install_name_tool", "-change", dep, f"@loader_path/{name}", str(cur)], check=True)

print(f"Вшито библиотек (.dylib): {len(seen)}")
PY

# Подписываем вшитые библиотеки и бинарники под Apple Silicon (изнутри наружу)
for f in "$APP/Contents/Helpers/lib/"*.dylib(N); do
    codesign --force --sign "$SIGN_IDENTITY" "$f" >/dev/null
done
for f in "$APP/Contents/Helpers/ipatool" "$APP/Contents/Helpers/zsign"; do
    [ -f "$f" ] && codesign --force --sign "$SIGN_IDENTITY" "$f" >/dev/null
done

# 2. Вшиваем офлайн-базу приложений
fetch_catalog_file() {
    local name="$1"
    local dest="Resources/Catalog/$name"
    shift
    if [ "$OFFLINE" -eq 0 ]; then
        for url in "$@"; do
            if curl -fsSL --connect-timeout 8 --max-time 20 "$url" -o "${dest}.tmp" 2>/dev/null && [ -s "${dest}.tmp" ]; then
                mv "${dest}.tmp" "$dest"
                echo "Вшита база: $name"
                return 0
            fi
            rm -f "${dest}.tmp"
        done
    fi
    [ -s "$dest" ] && echo "Использована кэшированная база: $name" || echo "Пропущена база: $name"
}

fetch_catalog_file "catalog.txt" \
    "https://raw.githubusercontent.com/krohoborapp/krohobor/main/catalog.txt" \
    "https://cdn.jsdelivr.net/gh/krohoborapp/krohobor@main/catalog.txt"

fetch_catalog_file "AppsList.txt" \
    "https://raw.githubusercontent.com/kda2495/IPA_Downloader/main/Files/AppsList.txt" \
    "https://cdn.jsdelivr.net/gh/kda2495/IPA_Downloader@main/Files/AppsList.txt"

fetch_catalog_file "availability.json" \
    "https://raw.githubusercontent.com/krohoborapp/krohobor/data/availability.json" \
    "https://cdn.jsdelivr.net/gh/krohoborapp/krohobor@data/availability.json"

cp -R Resources/Catalog/. "$APP/Contents/Resources/Catalog/"

# 3. Иконки (AppIcon.icon и UIcon.icon за один проход в Assets.car)
ICON_PLIST_ENTRY="<key>CFBundleIconFile</key><string>AppIcon</string>"
if [ -d "Resources/AppIcon.icon" ]; then
    ACTOOL_INPUTS=("Resources/AppIcon.icon")
    [ -e "UIcon.icon" ] && ACTOOL_INPUTS+=("UIcon.icon")
    TMP_PLIST="$(mktemp)"
    xcrun actool "${ACTOOL_INPUTS[@]}" \
        --compile "$APP/Contents/Resources" \
        --output-format human-readable-text --errors --warnings \
        --app-icon AppIcon \
        --include-all-app-icons \
        --enable-on-demand-resources NO \
        --development-region en \
        --target-device mac \
        --minimum-deployment-target 14.0 \
        --platform macosx \
        --output-partial-info-plist "$TMP_PLIST" </dev/null
    rm -f "$TMP_PLIST"
    ICON_PLIST_ENTRY="<key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>"
elif [ -f "Resources/AppIcon.icns" ]; then
    cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

# Резервный UIcon.icns для иконки установщика
if [ -e "UIcon.icon" ]; then
    UICON_TMP="$(mktemp -d)"
    xcrun actool "UIcon.icon" \
        --compile "$UICON_TMP" \
        --app-icon UIcon \
        --platform macosx \
        --target-device mac \
        --minimum-deployment-target 14.0 \
        --output-partial-info-plist "$UICON_TMP/uicon.plist" >/dev/null 2>&1 || true
    if [ -f "$UICON_TMP/UIcon.icns" ]; then
        cp "$UICON_TMP/UIcon.icns" "$APP/Contents/Resources/UIcon.icns"
        echo "Вшита иконка установщика: UIcon.icon"
    fi
    rm -rf "$UICON_TMP"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>KOFFi</string>
    <key>CFBundleDisplayName</key><string>KOFFi</string>
    <key>CFBundleExecutable</key><string>KOFFi</string>
    <key>CFBundleIdentifier</key><string>com.korenkoff.koffi</string>
    ${ICON_PLIST_ENTRY}
    <key>CFBundleVersion</key><string>${APP_VERSION}</string>
    <key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
    <key>CFBundleDevelopmentRegion</key><string>ru</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>ru</string>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>iOS App Package</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>ipa</string>
            </array>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.apple.itunes.ipa</string>
            </array>
        </dict>
    </array>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Подписываем сам бандл без устаревшего --deep (хелперы и dylib уже подписаны выше)
codesign --force --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
touch "$APP"
echo "Готово: $(pwd)/$APP v${APP_VERSION} ($(du -sh "$APP" | awk '{print $1}'))"
