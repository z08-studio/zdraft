#!/usr/bin/env bash
set -euo pipefail
[[ $# == 1 ]] || { printf 'Usage: %s APP_BUNDLE\n' "$0" >&2; exit 1; }
app="$1"
plist="$app/Contents/Info.plist"
read_plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
[[ "$(read_plist CFBundleIdentifier)" == com.bearwang.zdraft.app ]]
[[ "$(read_plist ZDraftBuildChannel)" == production ]]
[[ "$(read_plist CFBundleName)" == zDraft && "$(read_plist CFBundleDisplayName)" == zDraft ]]
[[ "$(read_plist ZDraftApplicationSupportDirectory)" == zdraft ]]
[[ "$(read_plist CFBundleShortVersionString)" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
build="$(bash "$(dirname "$0")/mac-build-number.sh" "$(read_plist CFBundleShortVersionString)")"
[[ "$(read_plist CFBundleVersion)" == "$build" ]]
sparkle="$(dirname "$0")/../Packaging/Sparkle.plist"
for key in SUFeedURL SUPublicEDKey SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier \
    SUSignedFeedFailureExpirationInterval SUAllowsPackageUpdates SUEnableAutomaticChecks SUAutomaticallyUpdate; do
    [[ "$(read_plist "$key")" == "$(/usr/libexec/PlistBuddy -c "Print :$key" "$sparkle")" ]]
done
[[ -x "$app/Contents/Frameworks/Sparkle.framework/Versions/Current/Autoupdate" ]]
# Require Apple's Developer ID leaf certificate, not a development or ad-hoc signature.
codesign --verify --deep --strict -R '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
metadata="$(codesign -d --verbose=4 "$app" 2>&1)"
[[ "$metadata" == *'runtime)'* && "$metadata" == *'Timestamp='* ]]
printf 'Production identity, update feed, version and Developer ID signature verified.\n'
