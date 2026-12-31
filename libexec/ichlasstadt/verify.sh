#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

for c in readlink dirname tail head awk sha256sum; do
    command -v "$c" >/dev/null 2>&1 || {
        echo "${0##*/}: не найдена обязательная команда: $c" >&2
        exit 1
    }
done

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/../.." && pwd -P) || exit 1

rel_path() {
    printf '%s\n' "${1#"$ROOT"/}"
}

# Подключаемые помощники проверяются встроенной копией логики до source,
# чтобы не доверять их содержимому.
bootstrap_signature_valid() {
    local script=$1 last prev expected actual
    last=$(tail -n 1 -- "$script") || return 1
    prev=$(tail -n 2 -- "$script" | head -n 1) || return 1
    expected=$(awk '{print $3}' <<<"$last") || return 1
    actual=$(head -n -1 -- "$script" | sha256sum | awk '{print $1}') || return 1
    [[ "$last" == "# sha256: "* &&
       "$prev" =~ ^#\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$ &&
       "$expected" == "$actual" ]]
}

# Сначала проверяем и подключаем общий модуль: он же проверяет внутренний
# маркер вызова до остальной работы verify.sh.
path="$ROOT/libexec/ichlasstadt/common.sh"
rel=$(rel_path "$path")
[[ -f "$path" && -r "$path" && -s "$path" ]] || {
    echo "Проверка целостности не пройдена: файл $rel отсутствует или недоступен." >&2
    exit 1
}
if ! bootstrap_signature_valid "$path"; then
    echo "Проверка целостности не пройдена: у скрипта $rel отсутствует или устарела подпись SHA-256." >&2
    echo "  Запустите ./init.sh stamp, чтобы пересчитать подписи скриптов." >&2
    exit 1
fi
source "$path"

path="$ROOT/libexec/ichlasstadt/script-signature.sh"
rel=$(rel_path "$path")
[[ -f "$path" && -r "$path" && -s "$path" ]] || {
    echo "Проверка целостности не пройдена: файл $rel отсутствует или недоступен." >&2
    exit 1
}
if ! bootstrap_signature_valid "$path"; then
    echo "Проверка целостности не пройдена: у скрипта $rel отсутствует или устарела подпись SHA-256." >&2
    echo "  Запустите ./init.sh stamp, чтобы пересчитать подписи скриптов." >&2
    exit 1
fi
source "$path"

verify_sha256() {
    local file=$1 expected=$2 actual rel
    rel=$(rel_path "$file")
    actual=$(sha256sum -- "$file" | awk '{print $1}')
    [[ "$actual" == "$expected" ]] || {
        echo "Проверка целостности не пройдена: SHA-256 файла $rel не совпадает." >&2
        echo "  Ожидалось: $expected" >&2
        echo "  Получено:  $actual" >&2
        echo "  Если файл заменён намеренно, обновите строку verify_sha256" >&2
        echo "  в libexec/ichlasstadt/verify.sh." >&2
        exit 1
    }
}

shopt -s nullglob
for script in "$ROOT"/bin/*.sh "$ROOT"/libexec/ichlasstadt/*.sh "$ROOT"/libexec/ichlasstadt/*.py; do
    rel=$(rel_path "$script")
    [[ -f "$script" && -r "$script" && -s "$script" && -x "$script" ]] || {
        echo "Ошибка проверки: файл $rel должен существовать, быть не пустым, доступным для чтения и исполняемым." >&2
        exit 1
    }
    if ! script_signature_valid "$script"; then
        echo "Проверка целостности не пройдена: у скрипта $rel отсутствует или устарела подпись SHA-256." >&2
        echo "  Запустите ./init.sh stamp, чтобы пересчитать подписи скриптов." >&2
        exit 1
    fi
done

for f in "$IMG" "$EXT"; do
    [[ -f "$f" && -r "$f" && -w "$f" && -s "$f" ]] || {
        echo "Ошибка проверки: образ диска $(rel_path "$f") отсутствует, недоступен для чтения или записи либо пуст." >&2
        exit 1
    }
done

[[ -f "$OVMF_CODE" && -r "$OVMF_CODE" && -s "$OVMF_CODE" ]] || {
    echo "Ошибка проверки: код UEFI $(rel_path "$OVMF_CODE") отсутствует, недоступен для чтения или пуст." >&2
    exit 1
}
[[ -f "$OVMF_VARS_ORIG" && -r "$OVMF_VARS_ORIG" && -s "$OVMF_VARS_ORIG" ]] || {
    echo "Ошибка проверки: исходные переменные UEFI $(rel_path "$OVMF_VARS_ORIG") отсутствуют, недоступны для чтения или пусты." >&2
    exit 1
}

if [[ "$REPAIR" == 1 ]]; then
    for f in "$ISO" "$VIRTIO_ISO"; do
        [[ -f "$f" && -r "$f" && -s "$f" ]] || {
            echo "Ошибка проверки: ISO-образ $(rel_path "$f") отсутствует, недоступен для чтения или пуст." >&2
            exit 1
        }
    done
fi

verify_sha256 "$OVMF_CODE" 6dcda1b2096375384c436de6335d6091097221e2661adfe78cb666ddfb865fd5
verify_sha256 "$OVMF_VARS_ORIG" 6ed987af3a3c155be71665f510eae3e007eda9b8b94afd59d45e91c4a11565cc
if [[ "$REPAIR" == 1 ]]; then
    verify_sha256 "$ISO" f4314e8547db7e9f8914fa57af74e145714e828c41cd6ab7b59cce5943e5089d
    verify_sha256 "$VIRTIO_ISO" b496765e62b2b5abb713a32f6b84563a43d494a638d4217cdc947ec9e4572d2b
fi

# 2027-01-01T05:46:39
# sha256: 586d6db04a288b0338d21779487115fa20322d6e43688d3b5474b7eff349c8a1
