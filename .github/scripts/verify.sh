#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
if ! ROOT=$(git -C "$(dirname -- "$SELF")" rev-parse --show-toplevel 2>/dev/null); then
    if ! ROOT=$(git rev-parse --show-toplevel 2>/dev/null); then
        ROOT=$(cd -- "$(dirname -- "$SELF")/../.." && pwd -P) || exit 1
    fi
fi
FILE="$ROOT/init.sh"

die() {
    echo "verify: $*" >&2
    exit 1
}

[[ -f "$FILE" ]] || die "missing $FILE"

last=$(tail -n 1 -- "$FILE")
prev=$(tail -n 2 -- "$FILE" | head -n 1)

[[ $prev =~ ^#\ ([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})$ ]] ||
    die "second-to-last line must be an ISO timestamp comment (# YYYY-MM-DDTHH:MM:SS)"
stamp=${BASH_REMATCH[1]}

parsed=$(date -d "$stamp" '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || true)
[[ $parsed == "$stamp" ]] || die "invalid timestamp: $stamp"

[[ $last =~ ^#\ sha256:\ ([0-9a-f]{64})$ ]] ||
    die "last line must be a SHA-256 comment (# sha256: <64 hex>)"
want=${BASH_REMATCH[1]}

# The recorded hash covers every byte before the final "# sha256:" line,
# including the timestamp line above it.
got=$(head -n -1 -- "$FILE" | sha256sum | awk '{ print $1 }')

if [[ $got != "$want" ]]; then
    die "SHA-256 mismatch: recorded $want, actual $got"
fi

echo "init.sh: OK ($stamp, sha256 $want)"
