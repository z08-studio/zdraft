#!/usr/bin/env bash
set -euo pipefail
[[ $# -ge 2 && $# -le 3 ]] || { printf 'Usage: %s APP_BUNDLE OUTPUT_DMG [SIGNING_IDENTITY]\n' "$0" >&2; exit 64; }
app="$1"
output="$2"
identity="${3:--}"
[[ -d "$app" && "$output" == *.dmg ]] || { printf 'An app bundle and .dmg output are required.\n' >&2; exit 65; }
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
[[ "$(basename "$output")" == "zdraft-$version.dmg" ]] || { printf 'DMG filename must match the app version.\n' >&2; exit 65; }
codesign --verify --deep --strict "$app"
mkdir -p "$(dirname "$output")"
# Build beside the destination so a failed image creation leaves the previous artifact intact.
staging="$(mktemp -d "$(dirname "$output")/.zdraft-dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/contents"
ditto "$app" "$staging/contents/zdraft.app"
ln -s /Applications "$staging/contents/Applications"
hdiutil create -volname Zdraft -fs HFS+ -format UDZO -srcfolder "$staging/contents" "$staging/installer.dmg"
if [[ "$identity" == - ]]; then
  codesign --sign - --identifier com.bearwang.zdraft.diskimage "$staging/installer.dmg"
else
  codesign --sign "$identity" --timestamp --identifier com.bearwang.zdraft.diskimage "$staging/installer.dmg"
fi
codesign --verify --strict "$staging/installer.dmg"
hdiutil verify "$staging/installer.dmg"
# A rebuilt DMG invalidates the previous signatures, even at the same version.
rm -f "${output%.dmg}.appcast.xml"
mv -f "$staging/installer.dmg" "$output"
printf 'Created %s. Open it and drag Zdraft to Applications.\n' "$output"
