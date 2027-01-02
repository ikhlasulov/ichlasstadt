#!/usr/bin/env bash
# Общие функции скриптов Ichlasstadt. Файл подключается через source.
# Маркер ICHLASSTADT_INTERNAL экспортирует usr/bin/init.sh для всех своих команд.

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

# 2027-01-02T17:17:23
# sha256: 48e95e037231b19b97ac2680270e93d6bac5e0b524d7ff90d81f7a0e72fb014b
