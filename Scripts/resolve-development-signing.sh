#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
mode="${1:-resolve}"
case "$mode" in
    resolve|--prefer-apple) [[ $# -le 1 ]] || exit 2 ;;
    --verify-bundle) [[ $# -eq 3 ]] || exit 2 ;;
    *) printf '%s\n' 'Usage: resolve-development-signing.sh [--prefer-apple | --verify-bundle APP IDENTITY]' >&2; exit 2 ;;
esac

fail() { printf '%s\n' "$1" >&2; exit 1; }
identity_output="$(security find-identity -v -p codesigning)" || fail 'Could not list valid code-signing identities.'
fingerprints=()
names=()
identity_pattern='^[[:space:]]*[0-9]+\)[[:space:]]+([0-9A-Fa-f]{40})[[:space:]]+"([^"]+)"[[:space:]]*$'
while IFS= read -r line; do
    if [[ "$line" =~ $identity_pattern ]]; then
        fingerprint="$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:lower:]' '[:upper:]')"
        # The same identity can appear through multiple keychains in the search list.
        duplicate=false
        for existing in "${fingerprints[@]:-}"; do
            if [[ "$existing" == "$fingerprint" ]]; then duplicate=true; break; fi
        done
        if [[ "$duplicate" == false ]]; then
            fingerprints+=("$fingerprint")
            names+=("${BASH_REMATCH[2]}")
        fi
    fi
done <<< "$identity_output"

requested=''
if [[ "$mode" == --verify-bundle ]]; then
    requested="$3"
elif [[ ${DEV_SIGNING_IDENTITY+x} ]]; then
    requested="$DEV_SIGNING_IDENTITY"
    [[ -n "$requested" ]] || fail 'DEV_SIGNING_IDENTITY must not be empty.'
elif [[ "$mode" != --prefer-apple ]]; then
    if requested="$(git -C "$repo_root" config --local --get zdraft.devSigningIdentity)"; then
        [[ -n "$requested" ]] || fail 'The pinned development signing identity is empty. Run make configure-dev-signing.'
    else
        status=$?
        [[ $status -eq 1 ]] || fail 'Could not read local development signing configuration.'
        requested='zdraft Local Development'
    fi
fi

matches=()
for ((index = 0; index < ${#fingerprints[@]}; index++)); do
    if [[ -n "$requested" ]]; then
        normalized="$(printf '%s' "$requested" | tr '[:lower:]' '[:upper:]')"
        if [[ "$requested" == "${names[$index]}" || "$normalized" == "${fingerprints[$index]}" ]]; then matches+=("$index"); fi
    elif [[ "${names[$index]}" == 'Apple Development:'* ]]; then
        matches+=("$index")
    fi
done
if [[ ${#matches[@]} -eq 0 ]]; then
    if [[ "$mode" == --prefer-apple && -z "$requested" ]]; then
        fail 'No valid Apple Development identity is available. Create or install it with its private key in Xcode, then run make configure-dev-signing.'
    fi
    fail "Missing or invalid development signing identity: $requested. A configured identity never falls back silently."
fi
if [[ ${#matches[@]} -gt 1 ]]; then
    fail 'Multiple matching development identities are available. Set DEV_SIGNING_IDENTITY to the exact certificate SHA-1 fingerprint.'
fi
selected="${matches[0]}"
fingerprint="${fingerprints[$selected]}"
name="${names[$selected]}"

if [[ "$mode" == --verify-bundle ]]; then
    app_bundle="$2"
    codesign --verify --deep --strict "$app_bundle" || fail 'The development bundle signature is invalid.'
    temporary_directory="$(mktemp -d "${TMPDIR:-/tmp}/zdraft-signature-verification.XXXXXX")"
    trap 'rm -rf "$temporary_directory"' EXIT
    # Certificates are public metadata; private keys and Keychain items are never exported.
    codesign -d --extract-certificates="$temporary_directory/certificate" "$app_bundle" || fail 'Could not inspect the development signing certificate.'
    actual="$(openssl x509 -inform DER -in "$temporary_directory/certificate0" -noout -fingerprint -sha1)"
    actual="$(printf '%s' "${actual#*=}" | tr -d ':' | tr '[:lower:]' '[:upper:]')"
    [[ "$actual" == "$fingerprint" ]] || fail 'The development bundle was signed with a different certificate than the selected identity.'
    case "$name" in
        Apple*|'Developer ID'*|'Mac Developer:'*|'iPhone '*|'iOS '*|'3rd Party Mac Developer'*)
            # A display name alone cannot prove an Apple-issued identity.
            codesign --verify --strict -R '=anchor apple generic' "$app_bundle" || fail 'The selected Apple-named identity does not have a valid Apple signing chain.'
            metadata="$(codesign -d --verbose=4 "$app_bundle" 2>&1)"
            team="$(printf '%s\n' "$metadata" | sed -n 's/^TeamIdentifier=//p')"
            [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail 'The Apple-signed development bundle has no valid TeamIdentifier.'
            ;;
    esac
else
    printf '%s\n' "$fingerprint"
fi
