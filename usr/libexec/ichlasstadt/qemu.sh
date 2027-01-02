#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

for c in readlink dirname; do
    command -v "$c" >/dev/null 2>&1 || {
        echo "${0##*/}: не найдена обязательная команда: $c" >&2
        exit 1
    }
done

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/../../.." && pwd -P) || exit 1
source "$ROOT/usr/libexec/ichlasstadt/common.sh"
QEMU="$ROOT/opt/qemu"
WINDOW_DECORATE="$ROOT/usr/libexec/ichlasstadt/window-decorate.sh"
KWIN_RULE="$ROOT/usr/libexec/ichlasstadt/kwin-rule.sh"
OVMF="$ROOT/usr/libexec/ichlasstadt/ovmf.sh"

[[ -x "$QEMU/AppRun" ]] ||
    die "Встроенный QEMU не найден или не является исполняемым: $QEMU/AppRun"
[[ -r "$QEMU/AppRun.sh" ]] ||
    die "Не найден вспомогательный скрипт QEMU: $QEMU/AppRun.sh"

# run.sh выставляет эти переменные только для запуска VM, чтобы подготовка
# NVRAM и правила KWin выполнялась после проверок diskctl.sh, непосредственно
# перед запуском QEMU. При прямом вызове init.sh qemu они не заданы.
if [[ "${ICHLASSTADT_VM_LAUNCH:-}" == 1 ]]; then
    "$OVMF" restore || die "Не удалось восстановить переменные UEFI"
fi

# QEMU SDL ставит свой заголовок со статусом и встроенную иконку. WM_CLASS
# идентифицирует окно как Ichlasstadt, а заголовок и _NET_WM_ICON выставляются
# через X11 (XWayland в сеансе KDE Plasma 6). Декоратор нужен только запускам
# с явно выбранным SDL-дисплеем.
export SDL_VIDEO_X11_WMCLASS=Ichlasstadt
WANT_SDL=0
prev=""
for arg in "$@"; do
    [[ "$prev" == -display && "$arg" == sdl* ]] && WANT_SDL=1
    [[ "$arg" == -display=sdl* ]] && WANT_SDL=1
    prev=$arg
done
if (( WANT_SDL )); then
    case "${ICHLASSTADT_KWIN:-}" in
        "") ;;
        remove)
            if ! "$KWIN_RULE" --remove; then
                echo "предупреждение: не удалось обновить правило KWin" >&2
            fi
            ;;
        *)
            if [[ "$ICHLASSTADT_KWIN" =~ ^([0-9]+)x([0-9]+)$ ]]; then
                if ! "$KWIN_RULE" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; then
                    echo "предупреждение: не удалось обновить правило KWin" >&2
                fi
            else
                die "Некорректный размер окна для правила KWin: $ICHLASSTADT_KWIN"
            fi
            ;;
    esac
    export SDL_VIDEODRIVER=x11
    # Помощник не должен удерживать блокировки, унаследованные от
    # diskctl.sh и run.sh. Двойное ветвление через подоболочку отделяет его от
    # процесса QEMU: после exec обёртки помощник не остаётся дочерним процессом
    # QEMU, и ранний выход не превращает его в зомби до конца работы VM.
    ( "$WINDOW_DECORATE" "$$" >/dev/null 7>&- 8>&- 9>&- & )
fi

# Не меняем рабочий каталог: относительные пути в аргументах QEMU должны
# разрешаться относительно каталога вызывающего процесса.
exec "$QEMU/AppRun" "$@"

# 2027-01-02T17:17:23
# sha256: 187608a2467e624a2f7f87994e0f063c49785d255b1768245469af39894064be
