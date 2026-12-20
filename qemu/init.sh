#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
HERE=$(cd -- "$(dirname -- "$SELF")" && pwd -P) || exit 1

[[ -f "$HERE/AppRun" && -x "$HERE/AppRun" ]] || {
    echo "Not an executable file: $HERE/AppRun" >&2
    exit 1
}

cd -- "$HERE" || exit 1
exec ./AppRun "$@"

# 2026-12-20T03:06:55
# sha256: 9272007fc0b1f29b48e3e4f7c109b99f55fae77991b2dfb08ea5ba2c519b63e5
