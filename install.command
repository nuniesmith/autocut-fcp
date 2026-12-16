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
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/AutoCutDesktop" "$app/Contents/MacOS/AutoCut"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>com.nuniesmith.autocut.desktop</string>
    <key>CFBundleExecutable</key><string>AutoCut</string>
    <key>CFBundleName</key><string>AutoCut</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
codesign --sign - "$app"
codesign --verify --strict "$app"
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
