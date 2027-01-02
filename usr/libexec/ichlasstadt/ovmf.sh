#!/usr/bin/env bash
# Управление переменными UEFI: восстановление OVMF_VARS.fd перед запуском
# QEMU и сохранение фиксированного снимка после успешного запуска.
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
require_cmds awk cat cp mv od rm sha256sum stat

CODE="$ROOT/usr/share/ichlasstadt/uefi/OVMF_CODE.fd"
ORIG="$ROOT/usr/share/ichlasstadt/uefi/OVMF_VARS.orig.fd"
VARS="$ROOT/var/lib/ichlasstadt/OVMF_VARS.fd"
GOLDEN="$ROOT/var/lib/ichlasstadt/OVMF_VARS.golden.fd"
GOLDEN_META="$ROOT/var/lib/ichlasstadt/OVMF_VARS.golden.meta"

usage() {
    cat >&2 <<'EOF'
Использование: ovmf.sh {restore|save}
EOF
    exit 2
}

# Снимок действителен, только если он есть, совпадает по размеру с исходным
# шаблоном, а его метаданные и SHA-256 соответствуют текущим OVMF_CODE/ORIG.
golden_valid() {
    local meta_code meta_vars meta_golden golden_sha
    [[ -s "$GOLDEN" && -r "$GOLDEN_META" ]] || return 1
    [[ "$(stat -c %s -- "$GOLDEN")" == "$(stat -c %s -- "$ORIG")" ]] || return 1
    read -r meta_code meta_vars meta_golden < "$GOLDEN_META" || return 1
    [[ -n "$meta_golden" ]] || return 1
    [[ "$meta_code" == "$(sha256sum -- "$CODE" | awk '{print $1}')" ]] || return 1
    [[ "$meta_vars" == "$(sha256sum -- "$ORIG" | awk '{print $1}')" ]] || return 1
    golden_sha=$(sha256sum -- "$GOLDEN" | awk '{print $1}') || return 1
    [[ "$golden_sha" == "$meta_golden" ]]
}

do_restore() {
    local source
    if golden_valid; then
        source=$GOLDEN
    else
        source=$ORIG
    fi
    cp -f -- "$source" "$VARS" ||
        die "Не удалось восстановить $VARS из $source"
}

# Проверяет, что хранилище переменных сжато: все записи в нём активны (байт
# состояния 0x3f), а не являются удалёнными или промежуточными (0x3c/0x3d).
# Снимок с такими устаревшими записями заставляет OVMF при каждой загрузке
# заново выполнять сборку мусора NVRAM.
vars_clean() {
    local file=$1
    [[ -r "$file" ]] || return 1
    od -An -v -tu1 -- "$file" | awk '
        { for (i = 1; i <= NF; i++) b[n++] = $i }
        END {
            off = 100  # 0x64: начало записей после заголовков OVMF_VARS
            total = 0
            stale = 0
            while (off + 60 <= n) {
                if (b[off] != 170 || b[off + 1] != 85) break
                if (b[off + 2] != 63) stale++
                ns = b[off + 36] + 256 * (b[off + 37] + 256 * (b[off + 38] + 256 * b[off + 39]))
                ds = b[off + 40] + 256 * (b[off + 41] + 256 * (b[off + 42] + 256 * b[off + 43]))
                if (ns <= 0 || ns > 2048 || ds > 65536) break
                total++
                off += 60 + ns + ds
                off = int((off + 3) / 4) * 4
            }
            exit (total > 0 && stale == 0) ? 0 : 1
        }'
}

do_save() {
    local code_sha vars_sha golden_sha tmp tmp_meta
    # Действующий снимок намеренно не обновляется последующими запусками,
    # кроме случая, когда он содержит устаревшие записи NVRAM. Такой снимок
    # заменяется сжатым состоянием, иначе каждая загрузка снова запускает
    # медленную сборку мусора OVMF.
    if golden_valid; then
        vars_clean "$GOLDEN" && return 0
        vars_clean "$VARS" || return 0
    fi

    tmp="$GOLDEN.tmp"
    tmp_meta="$GOLDEN_META.tmp"
    if ! cp -f -- "$VARS" "$tmp"; then
        echo "${0##*/}: предупреждение: не удалось сохранить снимок OVMF_VARS" >&2
        return 1
    fi
    if ! golden_sha=$(sha256sum -- "$tmp" | awk '{print $1}'); then
        rm -f -- "$tmp"
        echo "${0##*/}: предупреждение: не удалось сохранить снимок OVMF_VARS" >&2
        return 1
    fi
    code_sha=$(sha256sum -- "$CODE" | awk '{print $1}')
    vars_sha=$(sha256sum -- "$ORIG" | awk '{print $1}')
    if ! {
        printf '%s %s %s\n' "$code_sha" "$vars_sha" "$golden_sha" >"$tmp_meta" &&
        mv -f -- "$tmp" "$GOLDEN" &&
        mv -f -- "$tmp_meta" "$GOLDEN_META"
    }; then
        rm -f -- "$tmp" "$tmp_meta"
        echo "${0##*/}: предупреждение: не удалось сохранить снимок OVMF_VARS" >&2
        return 1
    fi
}

case "${1:-}" in
    restore) [[ $# -eq 1 ]] || usage; do_restore ;;
    save)    [[ $# -eq 1 ]] || usage; do_save ;;
    *)       usage ;;
esac

# 2027-01-02T17:17:23
# sha256: 587bc4e6ac7336bcf16edbd83962c2d7e5096b9511ccaee6c7eca50f28d37a69
