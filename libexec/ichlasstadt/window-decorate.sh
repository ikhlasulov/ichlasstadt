#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/../.." && pwd -P) || exit 1
ICON_DATA="$ROOT/share/ichlasstadt/icon.xprop"
ICON_SET="$ROOT/libexec/ichlasstadt/icon-set.py"

pid=${1:-}
if [[ -z "$pid" ]]; then
    echo "Использование: window-decorate.sh PID" >&2
    exit 2
fi

wid="" icon_wid=""
while kill -0 "$pid" 2>/dev/null; do
    if [[ -z "$wid" ]]; then
        for w in $(xprop -root _NET_CLIENT_LIST 2>/dev/null | grep -o '0x[0-9a-f]*' || true); do
            p=$(xprop -id "$w" _NET_WM_PID 2>/dev/null | awk '{print $3}') || p=""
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

# 2026-12-31T20:15:09
# sha256: 54eb2487fb4b7e155061addeedb5868a9fde3cf3f10130c34c4c5123a91391e4
