#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/../.." && pwd -P) || exit 1
ICON_DATA="$ROOT/share/ichlasstadt/icon.xprop"
ICON_SET="$ROOT/libexec/ichlasstadt/icon-set.py"

pid=${1:-}
if [[ $# -ne 1 || ! "$pid" =~ ^[0-9]+$ || "$pid" == 0 ]]; then
    echo "Использование: window-decorate.sh PID" >&2
    exit 2
fi

for c in xprop python3; do
    command -v "$c" >/dev/null 2>&1 || {
        echo "window-decorate: не найдена обязательная команда: $c" >&2
        exit 1
    }
done
[[ -r "$ICON_DATA" ]] || {
    echo "window-decorate: не найден файл значка: $ICON_DATA" >&2
    exit 1
}
[[ -r "$ICON_SET" ]] || {
    echo "window-decorate: не найден установщик значка: $ICON_SET" >&2
    exit 1
}

# Возвращает значение свойства без типа. Коды: 0 — значение получено,
# 1 — окно недоступно, 2 — свойство отсутствует.
get_prop() {
    local wid=$1 prop=$2 out
    out=$(xprop -id "$wid" -notype "$prop" 2>/dev/null) || return 1
    [[ "$out" == "$prop = "* ]] || return 2
    printf '%s' "${out#"$prop = "}"
}

find_window() {
    local root w line
    root=$(xprop -root _NET_CLIENT_LIST 2>&1) || {
        echo "window-decorate: не удалось прочитать список окон: $root" >&2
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

wid="" icon_wid="" icon_warn="" title_warn=""
while kill -0 "$pid" 2>/dev/null; do
    if [[ -z "$wid" ]]; then
        rc=0
        wid=$(find_window) || rc=$?
        if (( rc == 2 )); then
            exit 1
        fi
        if [[ -z "$wid" ]]; then
            sleep 0.2
            continue
        fi
        icon_wid=""
        icon_warn=""
        title_warn=""
    fi

    name_rc=0
    name=$(get_prop "$wid" _NET_WM_NAME) || name_rc=$?
    if (( name_rc == 1 )); then
        wid=""
        icon_wid=""
        continue
    fi
    wm_rc=0
    wm_name=$(get_prop "$wid" WM_NAME) || wm_rc=$?
    if (( wm_rc == 1 )); then
        wid=""
        icon_wid=""
        continue
    fi

    if (( name_rc != 0 || wm_rc != 0 )) ||
       [[ "$name" != '"Ichlasstadt"' || "$wm_name" != '"Ichlasstadt"' ]]; then
        title_err=""
        if ! title_err=$(xprop -id "$wid" -f _NET_WM_NAME 8u -set _NET_WM_NAME "Ichlasstadt" 2>&1) ||
           ! title_err=$(xprop -id "$wid" -f WM_NAME 8s -set WM_NAME "Ichlasstadt" 2>&1); then
            if [[ "$title_warn" != "$wid" ]]; then
                echo "window-decorate: не удалось установить заголовок окна $wid: $title_err" >&2
                title_warn=$wid
            fi
        else
            title_warn=""
        fi
    fi

    if [[ "$icon_wid" != "$wid" ]]; then
        icon_rc=0
        icon_err=$(python3 "$ICON_SET" "$wid" "$ICON_DATA" 2>&1) || icon_rc=$?
        if (( icon_rc == 0 )); then
            icon_wid=$wid
            icon_warn=""
        elif [[ "$icon_warn" != "$wid" ]]; then
            echo "window-decorate: не удалось установить иконку окна $wid: ${icon_err:-код $icon_rc}" >&2
            icon_warn=$wid
        fi
    fi

    sleep 0.2
done

# 2026-12-31T22:06:48
# sha256: 628e12c3d155d8469413d1a3b8b16503c7793fa3ba4ecf4e483a6d9c7804b3e9
