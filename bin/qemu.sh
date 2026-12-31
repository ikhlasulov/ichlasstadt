#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/.." && pwd -P) || exit 1
QEMU="$ROOT/opt/qemu"

[[ -f "$QEMU/AppRun" && -x "$QEMU/AppRun" ]] || {
    echo "Встроенный QEMU не найден или не является исполняемым: $QEMU/AppRun" >&2
    exit 1
}

cd -- "$QEMU" || exit 1
exec ./AppRun "$@"

# 2026-12-31T11:56:54
# sha256: 8aabbf426dad1e73c5c99a8a262c31df2879029ec377db0b6193c9888b7ac011
