#!/bin/bash
set -euo pipefail

tools=.build/artifacts/sparkle/Sparkle/bin
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
name=AutoCut-Apple-Silicon
cp "dist/$name.dmg" "$stage/"
git log -1 --format=%s | ruby -rcgi -e 'puts "<p>#{CGI.escapeHTML(STDIN.read.strip)}</p>"' > "$stage/$name.html"
prefix="https://github.com/nuniesmith/autocut-fcp/releases/download/v1.0.${AUTOCUT_BUILD}/"
printf '%s' "$SPARKLE_PRIVATE_KEY" | "$tools/generate_appcast" --ed-key-file - \
    --download-url-prefix "$prefix" --embed-release-notes --maximum-deltas 0 "$stage"
feed="$stage/appcast.xml"
printf '%s' "$SPARKLE_PRIVATE_KEY" | "$tools/sign_update" --ed-key-file - --verify "$feed"
url=$(xmllint --xpath 'string(//enclosure/@url)' "$feed")
[[ "$url" == "$prefix$name.dmg" ]]
signature=$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$feed")
printf '%s' "$SPARKLE_PRIVATE_KEY" | "$tools/sign_update" --ed-key-file - --verify "dist/$name.dmg" "$signature"
cp "$feed" dist/appcast.xml
