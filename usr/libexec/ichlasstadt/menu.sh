#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

for c in readlink dirname python3; do
    command -v "$c" >/dev/null 2>&1 || {
        echo "${0##*/}: не найдена обязательная команда: $c" >&2
        exit 1
    }
done

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/../../.." && pwd -P) || exit 1
source "$ROOT/usr/libexec/ichlasstadt/common.sh"

# TUI-меню установленных нативных программ и игр с вкладками «Софт» и «Игры».
# Реализация на curses находится в menu.py.
exec env LC_ALL=C.UTF-8 python3 -B "$ROOT/usr/libexec/ichlasstadt/menu.py" "$ROOT"

# 2027-01-02T17:17:23
# sha256: 6e803975e4b269a030d3310fd4ff7578c526d705f67551a3afba4823f52aee88
