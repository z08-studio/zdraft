#!/usr/bin/env bash
set -euo pipefail
sparkle="$1"
[[ "$(bash Scripts/mac-build-number.sh 0.8.0)" == 800 ]]
[[ "$(bash Scripts/mac-build-number.sh 0.8.1)" == 801 ]]
[[ "$(bash Scripts/mac-build-number.sh 0.10.0)" == 1000 ]]
if bash Scripts/mac-build-number.sh 0.8.100 >/dev/null 2>&1; then
    echo 'Overlapping Mac build numbers were accepted.' >&2
    exit 1
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/zdraft-sparkle-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
contents="$work/test bundle/zdraft.app/Contents"
plist="$contents/Info.plist"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp /usr/bin/true "$contents/MacOS/zdraft"
cp Packaging/Info.plist "$plist"
bash Scripts/embed-sparkle.sh "$sparkle" "$contents" - production
# Check the parsed bundle after PlistBuddy merges the updater settings. Duplicate keys can hide a declaration.
[[ "$(/usr/libexec/PlistBuddy -c 'Print :UTExportedTypeDeclarations:0:UTTypeIdentifier' "$plist")" == com.bearwang.zdraft.workspace ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :UTExportedTypeDeclarations:0:UTTypeTagSpecification:public.filename-extension:0' "$plist")" == zdraft ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :UTExportedTypeDeclarations:1:UTTypeIdentifier' "$plist")" == com.bearwang.zdraft.draft-order ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$plist")" == https://zdraft.app/downloads/appcast.xml ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SURequireSignedFeed' "$plist")" == true ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUScheduledCheckInterval' "$plist")" == 86400 ]]

# This fixture never opens the release keychain or uses a shipping key.
MAC_SPARKLE_PRIVATE_KEY="$(openssl rand -base64 32)"
export MAC_SPARKLE_PRIVATE_KEY
public_key="$(swift -e '
import CryptoKit
import Foundation
let seed = Data(base64Encoded: ProcessInfo.processInfo.environment["MAC_SPARKLE_PRIVATE_KEY"]!)!
print(try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation.base64EncodedString())
')"
/usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $public_key" -c 'Set :CFBundleVersion 10203' \
    -c 'Set :CFBundleShortVersionString 1.2.3' "$plist"
codesign --force --sign - "$work/test bundle/zdraft.app"
dmg="$work/zdraft-1.2.3.dmg"
feed="$work/zdraft-1.2.3.appcast.xml"
printf 'stale signatures\n' > "$feed"
bash Scripts/create-dmg.sh "$work/test bundle/zdraft.app" "$dmg"
[[ ! -e "$feed" ]]
# Keep Sparkle's extracted test app out of the release Mac's persistent cache.
if CFFIXED_USER_HOME="$work" MAC_SPARKLE_PRIVATE_KEY="$(openssl rand -base64 32)" \
    bash Scripts/generate-appcast.sh "$sparkle/bin" "$dmg" 1.2.3 >/dev/null 2>&1; then
    echo 'An appcast signed by an unrelated key was accepted.' >&2
    exit 1
fi
[[ ! -e "$feed" ]]
CFFIXED_USER_HOME="$work" bash Scripts/generate-appcast.sh "$sparkle/bin" "$dmg" 1.2.3
[[ -s "$feed" ]]
[[ "$(xmllint --nonet --xpath 'string(/rss/channel/item/*[local-name()="version"])' "$feed")" == 10203 ]]
[[ "$(xmllint --nonet --xpath 'string(/rss/channel/item/*[local-name()="shortVersionString"])' "$feed")" == 1.2.3 ]]
signature="$(xmllint --nonet --xpath 'string(/rss/channel/item/enclosure/@*[local-name()="edSignature"])' "$feed")"
printf 'modified' >> "$dmg"
if printf '%s\n' "$MAC_SPARKLE_PRIVATE_KEY" | "$sparkle/bin/sign_update" --ed-key-file - --verify "$dmg" "$signature" >/dev/null 2>&1; then
    printf 'Changed DMG passed signature verification.\n' >&2
    exit 1
fi
sed -i '' 's/zdraft-1\.2\.3\.dmg/zdraft-1.2.4.dmg/g' "$feed"
if printf '%s\n' "$MAC_SPARKLE_PRIVATE_KEY" | "$sparkle/bin/sign_update" --ed-key-file - --verify "$feed" >/dev/null 2>&1; then
    printf 'Changed feed passed signature verification.\n' >&2
    exit 1
fi
printf 'Sparkle framework, signed DMG and signed appcast checks passed.\n'
