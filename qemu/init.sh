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
