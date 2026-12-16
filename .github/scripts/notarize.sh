#!/bin/bash
set -euo pipefail
: "${APPLE_SIGNING_P12_B64:?}" "${APPLE_SIGNING_P12_PASSWORD:?}" "${APPLE_TEAM_ID:?}"
: "${ASC_KEY_ID:?}" "${ASC_PRIVATE_KEY_B64:?}"
# Team keys require an issuer UUID. Individual keys must omit --issuer.
issuer=$(printf '%s' "${ASC_ISSUER_ID:-}" | tr -d '[:space:]')
if [[ -n $issuer && ! $issuer =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]]; then
    echo '::error::Set ASC_ISSUER_ID to the App Store Connect Team Keys issuer UUID, or remove it for an individual API key.'
    exit 1
fi
work=$(mktemp -d)
auth=(--key "$work/key.p8" --key-id "$ASC_KEY_ID")
if [[ -n $issuer ]]; then auth+=(--issuer "$issuer"); fi
chain="$work/autocut.keychain-db"
original=()
while IFS= read -r path; do original+=("$path"); done < <(security list-keychains -d user | sed 's/^ *"//;s/"$//')
cleanup() {
    if [[ -d "$work/mount" ]]; then hdiutil detach "$work/mount" || true; fi
    security list-keychains -d user -s "${original[@]}" || true
    security delete-keychain "$chain" || true
    rm -rf "$work"
}
trap cleanup EXIT
password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$chain"
security set-keychain-settings -lut 3600 "$chain"
security unlock-keychain -p "$password" "$chain"
security list-keychains -d user -s "$chain" "${original[@]}"
printf '%s' "$APPLE_SIGNING_P12_B64" | base64 -D > "$work/signing.p12"
printf '%s' "$ASC_PRIVATE_KEY_B64" | base64 -D > "$work/key.p8"
security import "$work/signing.p12" -k "$chain" -P "$APPLE_SIGNING_P12_PASSWORD" -T /usr/bin/codesign
unset APPLE_SIGNING_P12_PASSWORD APPLE_SIGNING_P12_B64 ASC_PRIVATE_KEY_B64
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$chain" >/dev/null
identity=$(security find-identity -v -p codesigning "$chain" | awk -v team="($APPLE_TEAM_ID)" '/Developer ID Application:/ && index($0,team) {print $2}')
[[ $identity =~ ^[A-Fa-f0-9]{40}$ ]] || { echo 'Expected one valid Developer ID Application identity for this team'; exit 1; }
DEVELOPER_ID="$identity" ./install.command --dmg
dmg=dist/AutoCut-Apple-Silicon.dmg
codesign --timestamp --sign "$identity" "$dmg"
xcrun notarytool submit "$dmg" "${auth[@]}" --wait --timeout 25m --output-format json | tee "$work/result.json"
if ! jq -e '.status == "Accepted"' "$work/result.json" >/dev/null; then
    xcrun notarytool log "$(jq -r .id "$work/result.json")" "${auth[@]}"
    exit 1
fi
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
hdiutil attach -readonly -nobrowse -mountpoint "$work/mount" "$dmg"
app="$work/mount/AutoCut.app"
codesign --verify --deep --strict --verbose=2 "$app"
spctl --assess --type execute --verbose=2 "$app"
