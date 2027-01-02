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
ROOT=$(cd -- "$(dirname -- "$SELF")/../.." && pwd -P) || exit 1
source "$ROOT/libexec/ichlasstadt/common.sh"

# TUI-меню установленных нативных программ и игр с вкладками «Софт» и «Игры».
# Реализация на curses находится в menu.py.
exec env LC_ALL=C.UTF-8 python3 -B "$ROOT/libexec/ichlasstadt/menu.py" "$ROOT"

# 2027-01-01T12:34:29
# sha256: 72e8c5ff568022f139f688867cac778f5c8dcdfe52ab73b5ae60c2494b42ab04
