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
require_cmds cat tail head awk sha256sum mktemp chmod mv rm date

usage() {
    local status=${1:-2} fd=2
    [[ "$status" == 0 ]] && fd=1
    cat >&"$fd" <<'EOF'
Использование: init.sh stamp [-c|--check]
Команды:
  -c, --check    проверить подписи скриптов и закреплённые хэши OVMF без изменений
  -h, --help     показать эту справку
Без опций обновить устаревшие подписи скриптов и проверить закреплённые хэши OVMF.
Если закреплённые хэши OVMF устарели, они вручную обновляются в verify.sh, а команда завершается с кодом 1.
EOF
    exit "$status"
}

CHECK=0
[[ $# -le 1 ]] || usage
case "${1:-}" in
    "") ;;
    -c|--check) CHECK=1 ;;
    -h|--help) usage 0 ;;
    *) usage ;;
esac

source "$ROOT/usr/libexec/ichlasstadt/script-signature.sh"

shopt -s nullglob
scripts=("$ROOT"/usr/bin/*.sh "$ROOT"/usr/libexec/ichlasstadt/*.sh "$ROOT"/usr/libexec/ichlasstadt/*.py)
now=$(date +%Y-%m-%dT%H:%M:%S)
checked=0
outdated=0
updated=0
tmp=""
trap 'if [[ -n "$tmp" ]]; then rm -f -- "$tmp"; fi' EXIT

for script in "${scripts[@]}"; do
    checked=$((checked + 1))
    rel=${script#"$ROOT"/}

    if script_signature_valid "$script"; then
        continue
    fi

    if [[ "$CHECK" == 1 ]]; then
        outdated=$((outdated + 1))
        echo "Устарела подпись: $rel" >&2
        continue
    fi

    # Удаляем пустые строки в конце и остатки старой подписи, даже если она
    # повреждена (нет строки даты или формат отличается от ожидаемого).
    trim=$(awk '
        { lines[NR] = $0 }
        END {
            n = NR
            while (n > 0 && lines[n] == "") n--
            if (n > 0 && lines[n] ~ /^# sha256/) n--
            if (n > 0 && lines[n] ~ /^# [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T/) n--
            while (n > 0 && lines[n] == "") n--
            print NR - n
        }' "$script")

    tmp=$(mktemp "$script.XXXXXX")
    if [[ "$trim" -gt 0 ]]; then
        head -n -"$trim" -- "$script" >"$tmp"
    else
        cat -- "$script" >"$tmp"
    fi
    printf '\n# %s\n' "$now" >>"$tmp"
    hash=$(sha256sum -- "$tmp" | awk '{print $1}')
    printf '# sha256: %s\n' "$hash" >>"$tmp"
    chmod --reference="$script" -- "$tmp"
    mv -- "$tmp" "$script"
    tmp=""
    updated=$((updated + 1))
    echo "Подпись обновлена: $rel"
done

verify="$ROOT/usr/libexec/ichlasstadt/verify.sh"
verify_rel=${verify#"$ROOT"/}
pinned_total=0
pinned_stale=0

for spec in \
    "OVMF_CODE:usr/share/ichlasstadt/uefi/OVMF_CODE.fd" \
    "OVMF_VARS_ORIG:usr/share/ichlasstadt/uefi/OVMF_VARS.orig.fd"; do
    pinned_total=$((pinned_total + 1))
    var=${spec%%:*}
    file_rel=${spec#*:}
    file="$ROOT/$file_rel"
    expected=$(awk -v v="\"\$$var\"" '$1 == "verify_sha256" && $2 == v {print $3}' "$verify")
    if [[ ! -f "$file" || ! -r "$file" ]]; then
        pinned_stale=$((pinned_stale + 1))
        echo "Не удалось проверить файл $file_rel: файл отсутствует или недоступен для чтения." >&2
        if [[ -z "$expected" ]]; then
            echo "В $verify_rel не найдена закреплённая сумма для $file_rel (переменная \$$var)." >&2
        else
            echo "  Ожидаемый SHA-256: $expected" >&2
        fi
        echo "  Восстановите файл $file_rel и повторите проверку." >&2
        continue
    fi
    actual=$(sha256sum -- "$file" | awk '{print $1}')

    if [[ -n "$expected" && "$expected" == "$actual" ]]; then
        continue
    fi

    pinned_stale=$((pinned_stale + 1))
    if [[ -z "$expected" ]]; then
        echo "В $verify_rel не найдена закреплённая сумма для $file_rel (переменная \$$var)." >&2
    else
        echo "Устарел закреплённый хэш для $file_rel (хранится в $verify_rel)." >&2
    fi
    echo "  Фактический SHA-256: $actual" >&2
    echo "  Обновите строку в $verify_rel:" >&2
    echo "    verify_sha256 \"\$$var\" $actual" >&2
done

if [[ "$CHECK" == 1 ]]; then
    if (( outdated == 0 && pinned_stale == 0 )); then
        echo "Проверка пройдена: скриптов — $checked, закреплённых хэшей — $pinned_total, всё актуально."
        exit 0
    fi
    echo "Требуется обновление: устаревших подписей — $outdated, закреплённых хэшей — $pinned_stale." >&2
    exit 1
fi

if (( updated == 0 && pinned_stale == 0 )); then
    echo "Изменений нет: скриптов — $checked, закреплённых хэшей — $pinned_total, всё актуально."
elif (( pinned_stale == 0 )); then
    echo "Готово: обновлено подписей — $updated, скриптов проверено — $checked, закреплённые хэши актуальны."
else
    echo "Подписи обновлены: $updated из $checked скриптов." >&2
    echo "Но осталось обновить закреплённых хэшей — $pinned_stale. После правки $verify_rel запустите init.sh stamp снова." >&2
    exit 1
fi

# 2027-01-02T17:17:23
# sha256: fc28898fd0775957e1abc4f3ab24bdf75f7848cbc371071a74a7ee9ac1b931f3
