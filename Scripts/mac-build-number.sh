#!/usr/bin/env bash
set -euo pipefail
# 0.7.0 shipped as build 1. Keep later Mac builds monotonic across service-only tags.
if [[ $# != 1 || ! "$1" =~ ^(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)$ ]]; then
    echo 'Expected a stable Mac version with at most two digits each for minor and patch.' >&2
    exit 64
fi
printf '%d\n' "$((BASH_REMATCH[1] * 10000 + BASH_REMATCH[2] * 100 + BASH_REMATCH[3]))"
