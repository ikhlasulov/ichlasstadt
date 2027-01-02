#!/usr/bin/env bash
# Общая функция проверки подписи скриптов. Файл подключается через source.
# verify.sh содержит намеренную копию алгоритма (bootstrap_signature_valid):
# он проверяет этот файл до подключения, поэтому при изменении формата
# подписи обе реализации нужно менять синхронно.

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

# 2027-01-02T17:17:23
# sha256: 7de7681e2664d4bf25faf3c743091a1e0da3b1ca506d907fb54502c71c5c926a
