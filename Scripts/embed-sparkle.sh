#!/usr/bin/env bash
set -euo pipefail
[[ $# == 4 ]] || { printf 'Usage: %s SPARKLE_DIR CONTENTS_DIR IDENTITY CHANNEL\n' "$0" >&2; exit 64; }
source_dir="$1"
contents="$2"
identity="$3"
channel="$4"
framework="$contents/Frameworks/Sparkle.framework"
mkdir -p "$contents/Frameworks"
# Use SwiftPM's verified universal binary and preserve its versioned symlinks.
ditto "$source_dir/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$framework"
cp "$source_dir/LICENSE" "$contents/Resources/Sparkle-LICENSE"
if [[ "$channel" == production ]]; then
    /usr/libexec/PlistBuddy -c 'Merge Packaging/Sparkle.plist' "$contents/Info.plist"
fi

# Sign nested helpers before their parent, preserving the downloader sandbox.
sign=(codesign --force --sign "$identity")
if [[ "$identity" != - && "$channel" == production ]]; then
    sign+=(--options runtime --timestamp)
fi
version="$framework/Versions/Current"
"${sign[@]}" "$version/XPCServices/Installer.xpc"
"${sign[@]}" --preserve-metadata=entitlements "$version/XPCServices/Downloader.xpc"
"${sign[@]}" "$version/Autoupdate"
"${sign[@]}" "$version/Updater.app"
"${sign[@]}" "$framework"
codesign --verify --deep --strict "$framework"
