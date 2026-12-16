#!/usr/bin/env bash
set -euo pipefail
[[ $# -ge 2 && $# -le 3 && "${3:-}" =~ ^(--public)?$ ]] || {
  printf 'Usage: %s DMG VERSION [--public]\n' "$0" >&2; exit 64;
}
dmg="$1"
version="$2"
[[ -f "$dmg" && "$(basename "$dmg")" == "zdraft-$version.dmg" ]]
scripts="$(cd "$(dirname "$0")" && pwd)"
hdiutil verify "$dmg"
codesign --verify --strict "$dmg"
if [[ "${3:-}" == --public ]]; then
  codesign --verify --strict -R '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$dmg"
  xcrun stapler validate "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose=4 "$dmg"
fi
mount_root="$(mktemp -d "${TMPDIR:-/tmp}/zdraft-dmg-verify.XXXXXX")"
mounted=false
cleanup() {
  if [[ "$mounted" == true ]]; then
    # Never delete a mount point until detachment succeeds.
    hdiutil detach "$mount_root/volume" || return 1
  fi
  rm -rf "$mount_root"
}
trap cleanup EXIT
mkdir "$mount_root/volume"
hdiutil attach -readonly -nobrowse -mountpoint "$mount_root/volume" "$dmg" >/dev/null
mounted=true
app="$mount_root/volume/zDraft.app"
# HFS+ lookups ignore case. Check the actual entry that Finder displays.
[[ "$(find "$mount_root/volume" -mindepth 1 -maxdepth 1 -name '*.app' -exec basename {} \;)" == zDraft.app ]]
[[ -d "$app" && -L "$mount_root/volume/Applications" ]]
[[ "$(readlink "$mount_root/volume/Applications")" == /Applications ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" == "$version" ]]
codesign --verify --deep --strict "$app"
if [[ "${3:-}" == --public ]]; then
  "$scripts/verify-public-app.sh" "$app"
  spctl --assess --type execute --verbose=4 "$app"
fi
printf 'Verified DMG, app version %s, signature and Applications shortcut.\n' "$version"
