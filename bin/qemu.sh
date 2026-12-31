#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/.." && pwd -P) || exit 1
QEMU="$ROOT/opt/qemu"
WINDOW_DECORATE="$ROOT/libexec/ichlasstadt/window-decorate.sh"

[[ -f "$QEMU/AppRun" && -x "$QEMU/AppRun" ]] || {
    echo "Встроенный QEMU не найден или не является исполняемым: $QEMU/AppRun" >&2
    exit 1
}
[[ -r "$QEMU/AppRun.sh" ]] || {
    echo "Не найден вспомогательный скрипт QEMU: $QEMU/AppRun.sh" >&2
    exit 1
}

# QEMU SDL ставит свой заголовок со статусом и встроенную иконку. WM_CLASS
# связывает окно с .desktop-файлом Ichlasstadt, а заголовок и _NET_WM_ICON
# выставляются через X11 (XWayland в сеансе KDE Plasma). Декоратор нужен
# только запускам с явно выбранным SDL-дисплеем.
export SDL_VIDEO_X11_WMCLASS=Ichlasstadt
WANT_SDL=0
prev=""
for arg in "$@"; do
    [[ "$prev" == -display && "$arg" == sdl* ]] && WANT_SDL=1
    [[ "$arg" == -display=sdl* ]] && WANT_SDL=1
    prev=$arg
done
if (( WANT_SDL )) && [[ -n "${DISPLAY:-}" ]]; then
    export SDL_VIDEODRIVER=x11
    if [[ -x "$WINDOW_DECORATE" ]]; then
        # Помощник не должен удерживать блокировки, унаследованные от
        # diskctl.sh и run.sh.
        "$WINDOW_DECORATE" "$$" >/dev/null 7>&- 8>&- &
    else
        echo "qemu.sh: декоратор окна не найден или не исполняем: $WINDOW_DECORATE" >&2
    fi
fi

# Не меняем рабочий каталог: относительные пути в аргументах QEMU должны
# разрешаться относительно каталога вызывающего процесса.
exec "$QEMU/AppRun" "$@"

# 2026-12-31T22:31:10
# sha256: 8144d6fea2a5607673b2e04deedc8155dc91108fe28573b53bab970c7400b53e
