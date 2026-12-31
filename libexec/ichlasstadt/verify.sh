#!/usr/bin/env bash
set -euo pipefail
[[ "${ICHLASSTADT_INTERNAL:-}" == 1 ]] || {
    echo "verify.sh — внутренний скрипт; запускайте через bin/init.sh run" >&2
    exit 1
}

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
HERE=$(cd -- "$(dirname -- "$SELF")" && pwd -P) || exit 1
ROOT=$(cd -- "$HERE/../.." && pwd -P) || exit 1

rel_path() {
    printf '%s\n' "${1#"$ROOT"/}"
}

verify_sha256() {
    local file=$1 expected=$2 actual rel
    rel=$(rel_path "$file")
    actual=$(sha256sum -- "$file" | awk '{print $1}')
    [[ "$actual" == "$expected" ]] || {
        echo "Проверка целостности не пройдена: SHA-256 файла $rel не совпадает." >&2
        echo "  Ожидалось: $expected" >&2
        echo "  Получено:  $actual" >&2
        if [[ "$file" == "$QEMU" || "$file" == "$DISKCTL" ]]; then
            echo "  Если изменение намеренное, запустите ./bin/stamp.sh и обновите" >&2
            echo "  указанную им строку verify_sha256 в libexec/ichlasstadt/verify.sh." >&2
        fi
        exit 1
    }
}

shopt -s nullglob
for script in "$ROOT"/bin/*.sh "$ROOT"/libexec/ichlasstadt/*.sh "$ROOT"/libexec/ichlasstadt/*.py; do
    expected=$(tail -n 1 -- "$script" | awk '{print $3}')
    actual=$(head -n -1 -- "$script" | sha256sum | awk '{print $1}')
    [[ "$actual" == "$expected" ]] || {
        rel=$(rel_path "$script")
        echo "Проверка целостности не пройдена: у скрипта $rel отсутствует или устарела подпись SHA-256." >&2
        echo "  Запустите ./bin/stamp.sh, чтобы пересчитать подписи скриптов." >&2
        exit 1
    }
done

verify_sha256 "$QEMU" 042bb303d2d50461b779db2b593c1716f81fe32c35b5939a16655a6c9b8718e7
verify_sha256 "$DISKCTL" 6dd45d7d580d8b09f119a7aad62cc803d0eb5b98334af6897b268d705a17649c
verify_sha256 "$OVMF_CODE" 6dcda1b2096375384c436de6335d6091097221e2661adfe78cb666ddfb865fd5
verify_sha256 "$OVMF_VARS_ORIG" 6ed987af3a3c155be71665f510eae3e007eda9b8b94afd59d45e91c4a11565cc
if [[ "$REPAIR" == 1 ]]; then
    verify_sha256 "$ISO" f4314e8547db7e9f8914fa57af74e145714e828c41cd6ab7b59cce5943e5089d
    verify_sha256 "$VIRTIO_ISO" b496765e62b2b5abb713a32f6b84563a43d494a638d4217cdc947ec9e4572d2b
fi

for f in "$QEMU" "$DISKCTL"; do
    [[ -f "$f" && -x "$f" && -r "$f" && -s "$f" ]] || {
        echo "Ошибка проверки: файл $(rel_path "$f") должен существовать, быть не пустым, доступным для чтения и исполняемым." >&2
        exit 1
    }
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

# 2026-12-31T20:08:01
# sha256: 8d8190abf2d6eeba53a6d53d2d9756ee2c4e6d8447960d6d6d6028d96c7032b8
