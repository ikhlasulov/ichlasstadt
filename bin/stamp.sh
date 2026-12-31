#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
HERE=$(cd -- "$(dirname -- "$SELF")" && pwd -P) || exit 1
ROOT=$(cd -- "$HERE/.." && pwd -P) || exit 1

usage() {
    local status=${1:-2} fd=2
    [[ "$status" == 0 ]] && fd=1
    cat >&"$fd" <<'EOF'
Использование: stamp.sh [-c|--check]
Обновить подписи скриптов и проверить закреплённые хэши; с -c/--check только проверить.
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

shopt -s nullglob
scripts=("$ROOT"/bin/*.sh "$ROOT"/libexec/ichlasstadt/*.sh "$ROOT"/libexec/ichlasstadt/*.py)
now=$(date +%Y-%m-%dT%H:%M:%S)
checked=0
outdated=0
updated=0
tmp=""
trap 'if [[ -n "$tmp" ]]; then rm -f -- "$tmp"; fi' EXIT

for script in "${scripts[@]}"; do
    checked=$((checked + 1))
    last=$(tail -n 1 -- "$script")
    prev=$(tail -n 2 -- "$script" | head -n 1)
    expected=$(awk '{print $3}' <<<"$last")
    actual=$(head -n -1 -- "$script" | sha256sum | awk '{print $1}')
    rel=${script#"$ROOT"/}

    if [[ "$last" == "# sha256: "* && "$prev" =~ ^#\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$ && "$expected" == "$actual" ]]; then
        continue
    fi

    if [[ "$CHECK" == 1 ]]; then
        outdated=$((outdated + 1))
        echo "Устарела подпись: $rel" >&2
        continue
    fi

    trim=0
    if [[ "$last" == "# sha256: "* && "$prev" =~ ^#\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]; then
        trim=2
        [[ -z "$(tail -n 3 -- "$script" | head -n 1)" ]] && trim=3
    fi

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

verify="$ROOT/libexec/ichlasstadt/verify.sh"
verify_rel="libexec/ichlasstadt/verify.sh"
pinned_total=0
pinned_stale=0

for spec in \
    "OVMF_CODE:share/ichlasstadt/uefi/OVMF_CODE.fd" \
    "OVMF_VARS_ORIG:share/ichlasstadt/uefi/OVMF_VARS.orig.fd"; do
    pinned_total=$((pinned_total + 1))
    var=${spec%%:*}
    file_rel=${spec#*:}
    file="$ROOT/$file_rel"
    expected=$(awk -v v="\"\$$var\"" '$1 == "verify_sha256" && $2 == v {print $3}' "$verify")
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
    echo "Но осталось обновить закреплённых хэшей — $pinned_stale. После правки $verify_rel запустите stamp.sh снова." >&2
    exit 1
fi

# 2027-01-01T04:59:46
# sha256: 365fa524e90e5b3fe81773f9c9101e8e198556b1bf7b19ccde977d8b0abc67b6
