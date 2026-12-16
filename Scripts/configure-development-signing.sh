#!/usr/bin/env bash
set -euo pipefail

[[ $# -eq 0 ]] || { printf '%s\n' 'Set DEV_SIGNING_IDENTITY to choose an explicit certificate.' >&2; exit 2; }
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
fingerprint="$("$repo_root/Scripts/resolve-development-signing.sh" --prefer-apple)"
git -C "$repo_root" config --local zdraft.devSigningIdentity "$fingerprint"
printf 'Development signing identity pinned locally: %s\n' "$fingerprint"
