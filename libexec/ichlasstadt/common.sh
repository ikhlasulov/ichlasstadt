#!/usr/bin/env bash
# Общие функции скриптов Ichlasstadt. Файл подключается через source.
# Маркер ICHLASSTADT_INTERNAL экспортирует bin/init.sh для всех своих команд.

[[ "${ICHLASSTADT_INTERNAL:-}" == 1 ]] || {
    echo "${0##*/} — внутренний скрипт; запускайте через ./init.sh" >&2
    exit 1
}

die() {
    echo "${0##*/}: $*" >&2
    exit 1
}

need() {
    command -v "$1" >/dev/null 2>&1 || die "Не найдена обязательная команда: $1"
}

require_cmds() {
    local c
    for c in "$@"; do
        need "$c"
    done
}

# 2027-01-01T05:44:16
# sha256: 742e7d3087870bdea67e0d73c3d1ee21a96b1f759e93a7988b1f1481831c795e
