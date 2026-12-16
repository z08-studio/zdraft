#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/zdraft-dmg-tests.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
app="$fixture/source bundle/zdraft.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp /usr/bin/true "$app/Contents/MacOS/zdraft"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.example.zdraft.packaging-test</string>
<key>CFBundleExecutable</key><string>zdraft</string>
<key>CFBundleShortVersionString</key><string>1.2.3</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
printf 'signed resource\n' > "$app/Contents/Resources/fixture.txt"
codesign --force --sign - "$app"
output="$fixture/with spaces/zdraft-1.2.3.dmg"
bash "$repo/Scripts/create-dmg.sh" "$app" "$output"
bash "$repo/Scripts/verify-dmg.sh" "$output" 1.2.3
if bash "$repo/Scripts/verify-dmg.sh" "$output" 1.2.3 --public >/dev/null 2>&1; then
  printf 'FAIL: ad-hoc DMG passed public verification\n' >&2; exit 1
fi
if bash "$repo/Scripts/create-dmg.sh" "$app" "$fixture/zdraft-1.2.4.dmg" >/dev/null 2>&1; then
  printf 'FAIL: mismatched release version was packaged\n' >&2; exit 1
fi
before="$(shasum -a 256 "$output")"
feed="$fixture/with spaces/zdraft-1.2.3.appcast.xml"
printf 'previous feed\n' > "$feed"
printf 'tampered\n' >> "$app/Contents/Resources/fixture.txt"
if bash "$repo/Scripts/create-dmg.sh" "$app" "$output" >/dev/null 2>&1; then
  printf 'FAIL: invalid app signature was packaged\n' >&2; exit 1
fi
[[ "$before" == "$(shasum -a 256 "$output")" ]]
[[ "$(cat "$feed")" == 'previous feed' ]]
(cd "$repo" && bash Scripts/render-homebrew-cask.sh 1.2.3 "$output" "$fixture/zdraft.rb")
grep -F "${before%% *}" "$fixture/zdraft.rb" >/dev/null
grep -F 'zdraft-#{version}.dmg' "$fixture/zdraft.rb" >/dev/null
cp "$output" "$fixture/zdraft-1.2.3.zip"
if (cd "$repo" && bash Scripts/render-homebrew-cask.sh 1.2.3 "$fixture/zdraft-1.2.3.zip" "$fixture/wrong.rb") >/dev/null 2>&1; then
  printf 'FAIL: ZIP checksum was accepted for a DMG Cask\n' >&2; exit 1
fi
printf 'Real DMG packaging, mounting, signature and Cask checks passed.\n'
