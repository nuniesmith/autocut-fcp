#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

case "${1:-}" in
    --dmg) dest="dist/AutoCut-Apple-Silicon.dmg" ;;
    '') dest="$HOME/Applications/AutoCut.app" ;;
    *) echo "Usage: $0 [--dmg]" >&2; exit 1 ;;
esac
if [[ ${1:-} != --dmg && ( -e "$dest" || -L "$dest" ) ]]; then
    echo "Move $dest aside before installing. No files were replaced." >&2
    exit 1
fi

swift build -c release --disable-automatic-resolution --product AutoCutDesktop
parent=$(dirname "$dest")
mkdir -p "$parent"
stage=$(mktemp -d "$parent/.autocut.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/image/AutoCut.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
bin=$(swift build -c release --show-bin-path)
cp "$bin/AutoCutDesktop" "$app/Contents/MacOS/AutoCut"
cp Assets/Phone.png Assets/Gold.png "$app/Contents/Resources/"
icons="$stage/AutoCut.iconset"
mkdir "$icons"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Assets/AutoCut.png --out "$icons/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" Assets/AutoCut.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/AutoCut.icns"
ditto "$bin/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$app/Contents/Resources/Sparkle-LICENSE.txt"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>com.nuniesmith.autocut.desktop</string>
    <key>CFBundleExecutable</key><string>AutoCut</string>
    <key>CFBundleName</key><string>AutoCut</string>
    <key>CFBundleIconFile</key><string>AutoCut.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
plist="$app/Contents/Info.plist"
build=${AUTOCUT_BUILD:-1}
plutil -replace CFBundleVersion -string "$build" "$plist"
plutil -insert CFBundleShortVersionString -string "1.0.$build" "$plist"
if [[ -s dist/sparkle.pub ]]; then
    plutil -insert SUPublicEDKey -string "$(cat dist/sparkle.pub)" "$plist"
    plutil -insert SUFeedURL -string 'https://raw.githubusercontent.com/nuniesmith/autocut-fcp/main/dist/appcast.xml' "$plist"
    plutil -insert SUEnableAutomaticChecks -bool YES "$plist"
    plutil -insert SUScheduledCheckInterval -integer 86400 "$plist"
    plutil -insert SUAllowsAutomaticUpdates -bool NO "$plist"
    plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$plist"
    plutil -insert SURequireSignedFeed -bool YES "$plist"
    plutil -insert SURequireFeedBundleIdentifier -bool YES "$plist"
fi
if [[ -n ${DEVELOPER_ID:-} ]]; then
    framework="$app/Contents/Frameworks/Sparkle.framework"
    helpers="$framework/Versions/Current"
    sign=(codesign --force --timestamp --options runtime --sign "$DEVELOPER_ID")
    for helper in "$helpers"/XPCServices/*.xpc "$helpers/Updater.app" "$helpers/Autoupdate"; do
        "${sign[@]}" --preserve-metadata=entitlements "$helper"
    done
    "${sign[@]}" "$framework"
    "${sign[@]}" "$app"
else
    codesign --sign - "$app"
fi
codesign --verify --deep --strict "$app"
if [[ ${1:-} == --dmg ]]; then
    lipo "$app/Contents/MacOS/AutoCut" -verify_arch arm64
    ln -s /Applications "$stage/image/Applications"
    cp LICENSE "$stage/image/LICENSE.txt"
    hdiutil create -volname AutoCut -srcfolder "$stage/image" -fs HFS+ -format UDZO "$stage/AutoCut.dmg"
    hdiutil verify "$stage/AutoCut.dmg"
    mv "$stage/AutoCut.dmg" "$dest"
else
    mv "$app" "$dest"
    open "$dest"
fi
