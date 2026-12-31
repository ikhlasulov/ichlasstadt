#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/.." && pwd -P) || exit 1
QEMU="$ROOT/opt/qemu"
WINDOW_DECORATE="$ROOT/libexec/ichlasstadt/window-decorate.sh"

[[ -x "$QEMU/AppRun" ]] || {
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
if (( WANT_SDL )); then
    export SDL_VIDEODRIVER=x11
    # Помощник не должен удерживать блокировки, унаследованные от
    # diskctl.sh и run.sh.
    "$WINDOW_DECORATE" "$$" >/dev/null 7>&- 8>&- 9>&- &
fi

# Не меняем рабочий каталог: относительные пути в аргументах QEMU должны
# разрешаться относительно каталога вызывающего процесса.
exec "$QEMU/AppRun" "$@"

# 2027-01-01T04:59:33
# sha256: 2bb138656adf7abb48fa8b8ddabd72549ca39ce2f6fcc7380da6c4ddca9bf9ad
