#!/usr/bin/env bash
set -euo pipefail
signing_key="${MAC_SPARKLE_PRIVATE_KEY:-}"
unset MAC_SPARKLE_PRIVATE_KEY
[[ $# == 3 ]] || { printf 'Usage: %s SPARKLE_BIN DMG VERSION\n' "$0" >&2; exit 64; }
tools="$1"
dmg="$2"
version="$3"
build="$(bash "$(dirname "$0")/mac-build-number.sh" "$version")"
[[ -f "$dmg" && "$(basename "$dmg")" == "zdraft-$version.dmg" ]]
account=com.bearwang.zdraft.app
feed="$(dirname "$dmg")/zdraft-$version.appcast.xml"
# Isolate the stapled disk image. Never include other local builds or let
# generate_appcast prune archives in the maintainer's dist directory.
work="$(mktemp -d "$(dirname "$dmg")/.appcast.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp "$dmg" "$work/"
run_with_key() {
    local command="$1"
    shift
    if [[ -n "$signing_key" ]]; then
        printf '%s\n' "$signing_key" | "$tools/$command" --ed-key-file - "$@"
    else
        "$tools/$command" --account "$account" "$@"
    fi
}
run_with_key generate_appcast --maximum-deltas 0 --download-url-prefix https://zdraft.app/downloads/ \
    --link https://zdraft.app/download --full-release-notes-url https://zdraft.app/release-notes \
    -o "$work/appcast.xml" "$work"
read_feed() { xmllint --nonet --xpath "$1" "$work/appcast.xml"; }
[[ "$(read_feed 'count(/rss/channel/item)')" == 1 ]]
[[ "$(read_feed 'string(/rss/channel/*[local-name()="bundleIdentifier"])')" == "$account" ]]
[[ "$(read_feed 'string(/rss/channel/item/*[local-name()="version"])')" == "$build" ]]
[[ "$(read_feed 'string(/rss/channel/item/*[local-name()="shortVersionString"])')" == "$version" ]]
[[ "$(read_feed 'string(/rss/channel/item/enclosure/@url)')" == "https://zdraft.app/downloads/zdraft-$version.dmg" ]]
[[ "$(read_feed 'string(/rss/channel/item/enclosure/@length)')" == "$(stat -f %z "$dmg")" ]]
signature="$(read_feed 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])')"
[[ -n "$signature" ]]
run_with_key sign_update --verify "$dmg" "$signature"
run_with_key sign_update --verify "$work/appcast.xml"
mv -f "$work/appcast.xml" "$feed"
shasum -a 256 "$feed"
