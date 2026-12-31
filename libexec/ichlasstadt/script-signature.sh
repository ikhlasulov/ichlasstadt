#!/usr/bin/env bash
# Общие функции проверки подписи скриптов. Файл подключается через source.

[[ "${ICHLASSTADT_INTERNAL:-}" == 1 ]] || {
    echo "${0##*/} — внутренний скрипт; запускайте через ./init.sh" >&2
    exit 1
}

# Читает последние строки файла один раз и сохраняет их в переменных
# SCRIPT_SIG_LAST/SCRIPT_SIG_PREV/SCRIPT_SIG_EXPECTED/SCRIPT_SIG_ACTUAL.
# Вызывающий код (stamp.sh) может использовать их для удаления старой подписи
# без повторного чтения файла.
script_signature_refresh() {
    local script=$1
    SCRIPT_SIG_LAST=$(tail -n 1 -- "$script")
    SCRIPT_SIG_PREV=$(tail -n 2 -- "$script" | head -n 1)
    SCRIPT_SIG_EXPECTED=$(awk '{print $3}' <<<"$SCRIPT_SIG_LAST")
    SCRIPT_SIG_ACTUAL=$(head -n -1 -- "$script" | sha256sum | awk '{print $1}')
}

script_signature_valid() {
    script_signature_refresh "$1"
    [[ "$SCRIPT_SIG_LAST" == "# sha256: "* &&
       "$SCRIPT_SIG_PREV" =~ ^#\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$ &&
       "$SCRIPT_SIG_EXPECTED" == "$SCRIPT_SIG_ACTUAL" ]]
}

# 2027-01-01T05:44:16
# sha256: 7b7565b44a9bb1746564190f753b626144cc002f3f3906af214d68a27ba54e81
