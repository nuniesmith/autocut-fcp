#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

dest="$HOME/Applications/AutoCut.app"
if [[ -e "$dest" || -L "$dest" ]]; then
    echo "Move $dest aside before installing. No files were replaced." >&2
    exit 1
fi

swift build -c release --disable-automatic-resolution --product AutoCutDesktop
mkdir -p "$HOME/Applications"
stage=$(mktemp -d "$HOME/Applications/.autocut.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/AutoCut.app"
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
mv "$app" "$dest"
open "$dest"
