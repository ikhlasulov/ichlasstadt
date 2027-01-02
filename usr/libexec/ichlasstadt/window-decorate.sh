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
require_cmds xprop python3 grep sleep
ICON_DATA="$ROOT/usr/share/ichlasstadt/icon.xprop"
ICON_SET="$ROOT/usr/libexec/ichlasstadt/icon-set.py"

pid=${1:-}
if [[ $# -ne 1 || ! "$pid" =~ ^[1-9][0-9]*$ ]]; then
    echo "Использование: window-decorate.sh PID" >&2
    exit 2
fi
[[ -r "$ICON_DATA" ]] || die "не найден файл значка: $ICON_DATA"
[[ -r "$ICON_SET" ]] || die "не найден установщик значка: $ICON_SET"

find_window() {
    local root w line
    root=$(xprop -root _NET_CLIENT_LIST 2>&1) || {
        echo "${0##*/}: не удалось прочитать список окон: $root" >&2
        return 2
    }
    while read -r w; do
        [[ -n "$w" ]] || continue
        line=$(xprop -id "$w" -notype _NET_WM_PID 2>/dev/null) || continue
        [[ "$line" == "_NET_WM_PID = "* ]] || continue
        if [[ "${line#"_NET_WM_PID = "}" == "$pid" ]]; then
            printf '%s\n' "$w"
            return 0
        fi
    done < <(grep -o '0x[0-9a-fA-F]*' <<<"$root" || true)
    return 1
}

title_warn=""
icon_warn=""
icon_wid=""
watcher_pid=""

cleanup() {
    if [[ -n "$watcher_pid" ]] && kill -0 "$watcher_pid" 2>/dev/null; then
        kill "$watcher_pid" 2>/dev/null || true
        wait "$watcher_pid" 2>/dev/null || true
    fi
    watcher_pid=""
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

# SDL/QEMU при инициализации дисплея может пересоздать окно; ошибка на уже
# закрытом окне — штатная гонка, а не сбой декоратора.
window_exists() {
    xprop -id "$1" -notype _NET_WM_PID >/dev/null 2>&1
}

set_title() {
    local wid=$1 err
    if err=$(xprop -id "$wid" -f _NET_WM_NAME 8u -set _NET_WM_NAME "Ichlasstadt" 2>&1) &&
       err=$(xprop -id "$wid" -f WM_NAME 8s -set WM_NAME "Ichlasstadt" 2>&1); then
        title_warn=""
        return 0
    fi
    if ! window_exists "$wid"; then
        title_warn=""
        return 1
    fi
    if [[ "$title_warn" != "$wid" ]]; then
        echo "${0##*/}: не удалось установить заголовок окна $wid: $err" >&2
        title_warn=$wid
    fi
    return 1
}

set_icon() {
    local wid=$1 err rc=0
    err=$(python3 -B "$ICON_SET" "$wid" "$ICON_DATA" 2>&1) || rc=$?
    if (( rc == 0 )); then
        icon_wid=$wid
        icon_warn=""
        return 0
    fi
    if (( rc == 3 )) || ! window_exists "$wid"; then
        icon_warn=""
        return 1
    fi
    if [[ "$icon_warn" != "$wid" ]]; then
        echo "${0##*/}: не удалось установить иконку окна $wid: ${err:-код $rc}" >&2
        icon_warn=$wid
    fi
    return 1
}

while kill -0 "$pid" 2>/dev/null; do
    rc=0
    wid=$(find_window) || rc=$?
    if (( rc == 2 )); then
        exit 1
    fi
    if (( rc != 0 )); then
        sleep 0.2
        continue
    fi

    title_warn=""
    icon_warn=""
    icon_wid=""
    icon_attempts=0
    set_title "$wid" || true
    if ! set_icon "$wid"; then
        icon_attempts=1
    fi

    coproc WATCH { xprop -spy -id "$wid" -notype _NET_WM_NAME WM_NAME 2>/dev/null; }
    watcher_pid=$WATCH_PID
    watch_fd=${WATCH[0]}
    exec {WATCH[1]}>&-

    while kill -0 "$pid" 2>/dev/null; do
        rc=0
        IFS= read -r -t 0.5 line <&"$watch_fd" || rc=$?
        if (( rc > 128 )); then
            :
        elif (( rc != 0 )); then
            break
        else
            case "$line" in
                _NET_WM_NAME*|WM_NAME*)
                    if [[ "$line" != '_NET_WM_NAME = "Ichlasstadt"' &&
                          "$line" != 'WM_NAME = "Ichlasstadt"' ]]; then
                        set_title "$wid" || true
                        icon_wid=""
                        icon_attempts=0
                    fi
                    ;;
            esac
        fi
        if [[ "$icon_wid" != "$wid" ]] && (( icon_attempts < 3 )); then
            if ! set_icon "$wid"; then
                icon_attempts=$((icon_attempts + 1))
            fi
        fi
    done

    exec {watch_fd}<&-
    kill "$watcher_pid" 2>/dev/null || true
    wait "$watcher_pid" 2>/dev/null || true
    watcher_pid=""
    wid=""
done

# 2027-01-02T17:17:23
# sha256: de24c6aba9dcf2024fa76cd213241e8e7f554fb44ed4a85193341bf03cba8618
