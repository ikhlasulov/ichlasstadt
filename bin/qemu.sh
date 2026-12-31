#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/.." && pwd -P) || exit 1
QEMU="$ROOT/opt/qemu"
ICON_DATA="$ROOT/share/ichlasstadt/icon.xprop"
ICON_SET="$ROOT/libexec/ichlasstadt/icon-set.py"
WINDOW_DECORATE="$ROOT/libexec/ichlasstadt/window-decorate.sh"

[[ -f "$QEMU/AppRun" && -x "$QEMU/AppRun" ]] || {
    echo "Встроенный QEMU не найден или не является исполняемым: $QEMU/AppRun" >&2
    exit 1
}

# QEMU SDL ставит свой заголовок со статусом и встроенную иконку. WM_CLASS
# связывает окно с .desktop-файлом Ichlasstadt, а заголовок и _NET_WM_ICON
# выставляются через X11 (в Wayland — через XWayland).
export SDL_VIDEO_X11_WMCLASS=Ichlasstadt
export SDL_VIDEO_WAYLAND_WMCLASS=Ichlasstadt

WANT_SDL=0
prev=""
for arg in "$@"; do
    [[ "$prev" == -display && "$arg" == sdl* ]] && WANT_SDL=1
    [[ "$arg" == -display=sdl* ]] && WANT_SDL=1
    prev=$arg
done

cd -- "$QEMU" || exit 1
if (( WANT_SDL )) && [[ -n "${DISPLAY:-}" ]] &&
    command -v xprop >/dev/null 2>&1 &&
    command -v python3 >/dev/null 2>&1 &&
    xprop -root >/dev/null 2>&1 &&
    [[ -r "$ICON_DATA" && -r "$ICON_SET" && -x "$WINDOW_DECORATE" ]]; then
    export SDL_VIDEODRIVER=x11
    # Помощник не должен удерживать VM_LOCK (fd 8), унаследованный от diskctl.sh.
    "$WINDOW_DECORATE" "$$" >/dev/null 2>&1 8>&- &
fi
exec ./AppRun "$@"

# 2026-12-31T20:15:09
# sha256: 67b545d54c797ff9bb733889d68abd77febc22b45b6ffb182bedf6ab2e403adc
