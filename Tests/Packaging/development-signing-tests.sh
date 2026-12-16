#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/zdraft-signing-tests.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/Scripts" "$fixture/bin"
cp "$repo_root/Scripts/"{resolve-development-signing,configure-development-signing,setup-development-signing}.sh "$fixture/Scripts/"
cp "$repo_root/Makefile" "$fixture/Makefile"
cp "$repo_root/VERSION" "$fixture/VERSION"
git -C "$fixture" init -q
export TEST_IDENTITIES="$fixture/identities" TEST_SIGN_LOG="$fixture/sign-log"
export TEST_CERT_FINGERPRINT='BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB'
export TEST_APPLE_CHAIN_ACCEPT=1 TEST_TEAM_ID=ABCDE12345
cat > "$fixture/bin/security" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "$*" == 'find-identity -v -p codesigning' ]] || { printf 'Unexpected security command\n' >&2; exit 1; }
cat "$TEST_IDENTITIES"
SH
cat > "$fixture/bin/codesign" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$TEST_SIGN_LOG"
invalid() { printf 'Invalid codesign arguments\n' >&2; exit 2; }
case "${1:-}" in
    -d)
        [[ $# -eq 3 ]] || invalid
        case "$2" in
            --extract-certificates=?*)
                # codesign requires an optional prefix attached with '='. A separated
                # prefix becomes another target and must not pass this fixture.
                printf 'Synthetic public certificate\n' > "${2#--extract-certificates=}0"
                ;;
            --verbose=4) printf 'TeamIdentifier=%s\n' "$TEST_TEAM_ID" >&2 ;;
            *) invalid ;;
        esac
        ;;
    --verify)
        if [[ $# -eq 4 && "$2" == --deep && "$3" == --strict ]]; then
            :
        elif [[ $# -eq 5 && "$2" == --strict && "$3" == -R && "$4" == '=anchor apple generic' ]]; then
            [[ "$TEST_APPLE_CHAIN_ACCEPT" == 1 ]] || exit 1
        else
            invalid
        fi
        ;;
    *) invalid ;;
esac
SH
cat > "$fixture/bin/openssl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ $# -eq 8 && "$1" == x509 && "$2" == -inform && "$3" == DER && "$4" == -in \
    && -f "$5" && "$6" == -noout && "$7" == -fingerprint && "$8" == -sha1 ]] || {
    printf 'Unexpected OpenSSL command or missing extracted certificate\n' >&2; exit 1
}
printf 'sha1 Fingerprint=%s\n' "$TEST_CERT_FINGERPRINT"
SH
chmod +x "$fixture/bin/"* "$fixture/Scripts/"*.sh
export PATH="$fixture/bin:$PATH"
unset DEV_SIGNING_IDENTITY
resolver="$fixture/Scripts/resolve-development-signing.sh"
configure="$fixture/Scripts/configure-development-signing.sh"
checks=0
local_hash='AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
apple_hash='BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB'
other_hash='CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC'

assert_equal() {
    [[ "$1" == "$2" ]] || { printf 'FAIL: %s\nExpected: %s\nActual: %s\n' "$3" "$1" "$2" >&2; exit 1; }
    checks=$((checks + 1))
}
rejects() {
    local expected="$1" output
    shift
    if output="$("$@" 2>&1)"; then printf 'FAIL: expected rejection: %s\n' "$expected" >&2; exit 1; fi
    [[ "$output" == *"$expected"* ]] || { printf 'FAIL: expected %s, got %s\n' "$expected" "$output" >&2; exit 1; }
    checks=$((checks + 1))
}
write_identities() {
    cat > "$TEST_IDENTITIES" <<EOF
  1) $local_hash "zdraft Local Development"
  2) $apple_hash "Apple Development: Synthetic Tester (ABCDE12345)"
     2 valid identities found
EOF
}

write_identities
assert_equal "$local_hash" "$("$resolver")" 'Existing contributors retain the named local identity until configured'
assert_equal "$apple_hash" "$("$resolver" --prefer-apple)" 'Configuration selects the unique Apple Development identity'
"$configure" >/dev/null
assert_equal "$apple_hash" "$(git -C "$fixture" config --local --get zdraft.devSigningIdentity)" 'Configuration persists the exact public fingerprint locally'
assert_equal "$apple_hash" "$("$resolver")" 'The configured Apple fingerprint wins over legacy fallback'
assert_equal "$local_hash" "$(DEV_SIGNING_IDENTITY='zdraft Local Development' "$resolver")" 'An explicit override wins over the pin'
assert_equal "$apple_hash" "$(DEV_SIGNING_IDENTITY=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb "$resolver")" 'Exact fingerprints accept lowercase hex'
rejects 'must not be empty' env DEV_SIGNING_IDENTITY= "$resolver"
git -C "$fixture" config --local zdraft.devSigningIdentity "$other_hash"
rejects 'Missing or invalid' "$resolver"
git -C "$fixture" config --local zdraft.devSigningIdentity ''
rejects 'pinned development signing identity is empty' "$resolver"
git -C "$fixture" config --local --unset zdraft.devSigningIdentity

cat >> "$TEST_IDENTITIES" <<EOF
  3) $other_hash "Apple Development: Another Tester (ZYXWV98765)"
EOF
rejects 'Multiple matching' "$configure"
assert_equal "$apple_hash" "$(DEV_SIGNING_IDENTITY="$apple_hash" "$resolver" --prefer-apple)" 'An explicit fingerprint resolves multiple teams'
cat >> "$TEST_IDENTITIES" <<EOF
  4) DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD "Apple Development: Synthetic Tester (ABCDE12345)"
EOF
rejects 'Multiple matching' env DEV_SIGNING_IDENTITY='Apple Development: Synthetic Tester (ABCDE12345)' "$resolver"
write_identities
cat >> "$TEST_IDENTITIES" <<EOF
  3) $apple_hash "Apple Development: Synthetic Tester (ABCDE12345)"
EOF
assert_equal "$apple_hash" "$("$resolver" --prefer-apple)" 'Duplicate appearances of the same certificate do not cause ambiguity'
printf '  1) %s "zdraft Local Development"\n' "$local_hash" > "$TEST_IDENTITIES"
rejects 'No valid Apple Development identity' "$configure"
printf '     0 valid identities found\n' > "$TEST_IDENTITIES"
rejects 'Missing or invalid' "$resolver"
rejects 'No valid Apple Development identity' "$configure"
for name in 'Apple Development: Synthetic' 'Apple Distribution: Synthetic' 'Developer ID Application: Synthetic'; do
    rejects 'only self-signed local certificates' "$fixture/Scripts/setup-development-signing.sh" "$name"
done

write_identities
rejects 'Invalid codesign arguments' "$fixture/bin/codesign" -d --extract-certificates "$fixture/export" "$fixture/Synthetic.app"
rejects 'Invalid codesign arguments' "$fixture/bin/codesign" -d --extract-certificates="$fixture/export" "$fixture/Synthetic.app" extra-target
rejects 'Invalid codesign arguments' "$fixture/bin/codesign" --verify --strict -R 'anchor apple generic' "$fixture/Synthetic.app"
"$resolver" --verify-bundle "$fixture/Synthetic.app" "$apple_hash" >/dev/null 2>&1
checks=$((checks + 1))
rejects 'different certificate' env TEST_CERT_FINGERPRINT="$other_hash" "$resolver" --verify-bundle "$fixture/Synthetic.app" "$apple_hash"
rejects 'no valid TeamIdentifier' env TEST_TEAM_ID='not set' "$resolver" --verify-bundle "$fixture/Synthetic.app" "$apple_hash"
if TEST_APPLE_CHAIN_ACCEPT=0 "$resolver" --verify-bundle "$fixture/Synthetic.app" "$apple_hash" >/dev/null 2>&1; then
    printf 'FAIL: Apple-looking certificate name bypassed chain verification\n' >&2; exit 1
fi
checks=$((checks + 1))
: > "$TEST_SIGN_LOG"
TEST_CERT_FINGERPRINT="$local_hash" TEST_TEAM_ID='not set' TEST_APPLE_CHAIN_ACCEPT=0 \
    "$resolver" --verify-bundle "$fixture/Synthetic.app" "$local_hash" >/dev/null 2>&1
if grep -q 'anchor apple generic' "$TEST_SIGN_LOG"; then printf 'FAIL: legacy local identity incorrectly requires Apple chain\n' >&2; exit 1; fi
checks=$((checks + 1))

# Check real Make forwarding without building, signing or touching any installed app.
cat > "$fixture/fake-make.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" > forwarded-arguments
SH
chmod +x "$fixture/fake-make.sh"
mkdir -p "$fixture/zDraft Dev.app"
git -C "$fixture" config --local zdraft.devSigningIdentity "$other_hash"
rejects 'Missing or invalid' env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL -u MAKEFILES \
    /usr/bin/make -s --no-print-directory -C "$fixture" dev-app MAKE=./fake-make.sh
[[ -d "$fixture/zDraft Dev.app" && ! -e "$fixture/forwarded-arguments" ]] || {
    printf 'FAIL: missing pinned identity reached app packaging\n' >&2; exit 1
}
checks=$((checks + 1))
git -C "$fixture" config --local zdraft.devSigningIdentity "$apple_hash"
env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL -u MAKEFILES /usr/bin/make -s --no-print-directory -C "$fixture" dev-app MAKE=./fake-make.sh
for argument in "SIGNING_IDENTITY=$apple_hash" BUNDLE_IDENTIFIER=com.bearwang.zdraft.dev \
    'DISPLAY_NAME=zDraft Dev' 'APPLICATION_SUPPORT_DIRECTORY=zdraft Dev' BUILD_CHANNEL=development; do
    grep -Fx -- "$argument" "$fixture/forwarded-arguments" >/dev/null || { printf 'FAIL: missing forwarded argument: %s\n' "$argument" >&2; exit 1; }
    checks=$((checks + 1))
done
env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL -u MAKEFILES /usr/bin/make -s --no-print-directory -C "$fixture" \
    dev-app MAKE=./fake-make.sh DEV_SIGNING_IDENTITY="$local_hash"
grep -Fx "SIGNING_IDENTITY=$local_hash" "$fixture/forwarded-arguments" >/dev/null
checks=$((checks + 1))
printf 'Development signing packaging checks passed (%s).\n' "$checks"
