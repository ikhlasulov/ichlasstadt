#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/.." && pwd -P) || exit 1
QEMU="$ROOT/opt/qemu"
ICON_DATA="$ROOT/share/ichlasstadt/icon.xprop"
ICON_SET="$ROOT/libexec/ichlasstadt/icon-set.py"
KWIN_RULE="$ROOT/libexec/ichlasstadt/kwin-rule.sh"

[[ -f "$QEMU/AppRun" && -x "$QEMU/AppRun" ]] || {
    echo "Встроенный QEMU не найден или не является исполняемым: $QEMU/AppRun" >&2
    exit 1
}

# QEMU SDL ставит свой заголовок со статусом и встроенную иконку. WM_CLASS
# связывает окно с .desktop-файлом Ichlasstadt, а заголовок и _NET_WM_ICON
# выставляются через X11 (в Wayland — через XWayland).
export SDL_VIDEO_X11_WMCLASS=Ichlasstadt
export SDL_VIDEO_WAYLAND_WMCLASS=Ichlasstadt

decorate_window() {
    local pid=$1 wid="" icon_wid="" title w p
    while kill -0 "$pid" 2>/dev/null; do
        if [[ -z "$wid" ]]; then
            for w in $(xprop -root _NET_CLIENT_LIST 2>/dev/null | grep -o '0x[0-9a-f]*'); do
                p=$(xprop -id "$w" _NET_WM_PID 2>/dev/null | awk '{print $3}')
                if [[ "$p" == "$pid" ]]; then
                    wid=$w
                    break
                fi
            done
        fi
        if [[ -n "$wid" ]]; then
            title=$(xprop -id "$wid" _NET_WM_NAME WM_NAME 2>/dev/null || true)
            if [[ -z "$title" ]]; then
                wid=""
                icon_wid=""
            else
                if [[ "$title" != *'_NET_WM_NAME(UTF8_STRING) = "Ichlasstadt"'* ||
                      "$title" != *'WM_NAME(STRING) = "Ichlasstadt"'* ]]; then
                    xprop -id "$wid" -f _NET_WM_NAME 8u -set _NET_WM_NAME "Ichlasstadt" 2>/dev/null || true
                    xprop -id "$wid" -f WM_NAME 8s -set WM_NAME "Ichlasstadt" 2>/dev/null || true
                fi
                if [[ "$icon_wid" != "$wid" ]]; then
                    python3 "$ICON_SET" "$wid" "$ICON_DATA" || true
                    icon_wid=$wid
                fi
            fi
        fi
        sleep 0.5
    done
}

WANT_SDL=0
prev=""
for arg in "$@"; do
    [[ "$prev" == -display && "$arg" == sdl* ]] && WANT_SDL=1
    [[ "$arg" == -display=sdl* ]] && WANT_SDL=1
    prev=$arg
done

cd -- "$QEMU" || exit 1
if (( WANT_SDL )) && [[ -x "$KWIN_RULE" ]]; then
    "$KWIN_RULE" || true
fi
if (( WANT_SDL )) && [[ -n "${DISPLAY:-}" ]] &&
    command -v xprop >/dev/null 2>&1 &&
    command -v python3 >/dev/null 2>&1 &&
    xprop -root >/dev/null 2>&1 && [[ -r "$ICON_DATA" && -r "$ICON_SET" ]]; then
    export SDL_VIDEODRIVER=x11
    # Помощник не должен удерживать VM_LOCK (fd 8), унаследованный от diskctl.sh.
    decorate_window "$$" >/dev/null 2>&1 8>&- &
fi
exec ./AppRun "$@"

# 2026-12-31T20:07:54
# sha256: 3236576946eac00ad28571e576b37471024fae043ba86a6ada8474795266b538
