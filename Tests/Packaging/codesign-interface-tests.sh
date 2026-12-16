#!/usr/bin/env bash
set -euo pipefail

# Exercise the real macOS command parser against immutable system code. These
# checks neither sign code nor access a private key or an app's saved credentials.
fixture="$(mktemp -d "${TMPDIR:-/tmp}/zdraft-codesign-interface.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
target=/usr/bin/true
checks=0
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

/usr/bin/codesign --verify --deep --strict "$target"
checks=$((checks + 1))
/usr/bin/codesign --verify --strict -R '=anchor apple generic' "$target"
checks=$((checks + 1))
# Without '=', codesign treats this as a filename, not a literal requirement.
if (cd "$fixture" && /usr/bin/codesign --verify --strict -R 'anchor apple generic' "$target" >/dev/null 2>&1); then
    fail 'The requirement filename was unexpectedly accepted as a literal'
fi
checks=$((checks + 1))

(cd "$fixture" && /usr/bin/codesign -d --extract-certificates="$fixture/certificate" "$target" >/dev/null 2>&1)
[[ -s "$fixture/certificate0" && ! -e "$fixture/codesign0" ]] || fail 'The certificate prefix was not honored'
checks=$((checks + 1))
fingerprint="$(openssl x509 -inform DER -in "$fixture/certificate0" -noout -fingerprint -sha1)"
fingerprint="$(printf '%s' "${fingerprint#*=}" | tr -d ':' | tr '[:lower:]' '[:upper:]')"
[[ "$fingerprint" =~ ^[A-F0-9]{40}$ ]] || fail 'Could not read the exported certificate SHA-1'
checks=$((checks + 1))
metadata="$(/usr/bin/codesign -d --verbose=4 "$target" 2>&1)"
[[ "$metadata" == *'Identifier='* && "$metadata" == *'Authority='* ]] || fail 'Missing code-signing metadata'
checks=$((checks + 1))
printf 'Real codesign interface checks passed (%s).\n' "$checks"
