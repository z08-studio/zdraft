#!/bin/bash

set -euo pipefail

# Reuse the named zdraft identity after setup to keep development signatures consistent.
identity_name="${1:-zdraft Local Development}"
case "$identity_name" in
    Apple*|'Developer ID'*|'Mac Developer:'*|'iPhone '*|'iOS '*|'3rd Party Mac Developer'*)
        printf '%s\n' 'This legacy setup creates only self-signed local certificates. Use Xcode for Apple certificates, then run make configure-dev-signing.' >&2
        exit 1
        ;;
esac
default_keychain="$(
    security default-keychain -d user \
        | sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//'
)"

if security find-identity -v -p codesigning "$default_keychain" \
    | grep -F "\"$identity_name\"" >/dev/null; then
    printf 'Development signing identity already exists: %s\n' "$identity_name"
    exit 0
fi

command -v openssl >/dev/null || {
    printf 'OpenSSL is required to create the local development identity.\n' >&2
    exit 1
}

temporary_directory="$(mktemp -d /tmp/zdraft-development-signing.XXXXXX)"
cleanup() {
    rm -rf "$temporary_directory"
}
trap cleanup EXIT

certificate_path="$temporary_directory/certificate.pem"
private_key_path="$temporary_directory/private-key.pem"
identity_path="$temporary_directory/identity.p12"
identity_password="$(openssl rand -hex 24)"

openssl req \
    -x509 \
    -newkey rsa:2048 \
    -keyout "$private_key_path" \
    -out "$certificate_path" \
    -sha256 \
    -days 3650 \
    -nodes \
    -subj "/CN=$identity_name/O=zdraft/OU=Local Development" \
    -addext "basicConstraints=critical,CA:false" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=codeSigning" \
    >/dev/null 2>&1

# macOS Keychain imports PKCS#12 files using the legacy algorithms emitted here.
openssl pkcs12 \
    -legacy \
    -export \
    -out "$identity_path" \
    -inkey "$private_key_path" \
    -in "$certificate_path" \
    -passout "pass:$identity_password"

security import "$identity_path" \
    -k "$default_keychain" \
    -P "$identity_password" \
    -T /usr/bin/codesign \
    >/dev/null

# Trust is scoped to code signing so this local certificate cannot become a
# general-purpose TLS or email trust root.
security add-trusted-cert \
    -r trustRoot \
    -p codeSign \
    -k "$default_keychain" \
    "$certificate_path"

security find-identity -v -p codesigning "$default_keychain" \
    | grep -F "\"$identity_name\"" >/dev/null

printf 'Created development signing identity: %s\n' "$identity_name"
