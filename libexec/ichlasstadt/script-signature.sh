#!/usr/bin/env bash
# Общая функция проверки подписи скриптов. Файл подключается через source.

[[ "${ICHLASSTADT_INTERNAL:-}" == 1 ]] || {
    echo "${0##*/} — внутренний скрипт; запускайте через ./init.sh" >&2
    exit 1
}

script_signature_valid() {
    local script=$1 last prev expected actual
    last=$(tail -n 1 -- "$script") || return 1
    prev=$(tail -n 2 -- "$script" | head -n 1) || return 1
    expected=$(awk '{print $3}' <<<"$last") || return 1
    actual=$(head -n -1 -- "$script" | sha256sum | awk '{print $1}') || return 1
    [[ "$last" == "# sha256: "* &&
       "$prev" =~ ^#\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$ &&
       "$expected" == "$actual" ]]
}

# 2027-01-01T06:14:03
# sha256: c51ac49d1a894c84055de13fd102159da7f4bb34cff2586a927f142a55910b3d
