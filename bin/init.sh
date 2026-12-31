#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
export ICHLASSTADT_INTERNAL=1

for c in readlink dirname; do
    command -v "$c" >/dev/null 2>&1 || {
        echo "${0##*/}: не найдена обязательная команда: $c" >&2
        exit 1
    }
done

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/.." && pwd -P) || exit 1
source "$ROOT/libexec/ichlasstadt/common.sh"
require_cmds cat

usage() {
    local status=${1:-2} fd=2
    [[ "$status" == 0 ]] && fd=1
    cat >&"$fd" <<'EOF'
Использование: init.sh [КОМАНДА [АРГУМЕНТЫ...]]
Команды:
  run [-r|--repair]     запустить виртуальную машину (по умолчанию)
  mount                 смонтировать external.raw в mnt/
  umount                размонтировать mnt/ и отсоединить loop-устройство
  stamp [-c|--check]    проверить или обновить подписи скриптов и хэши OVMF
  qemu [АРГУМЕНТЫ...]   запустить встроенный QEMU напрямую
  -h, --help            показать эту справку
EOF
    exit "$status"
}

fail_usage() {
    echo "$1" >&2
    usage
}

case "${1-run}" in
    run)
        (( $# == 0 )) || shift
        exec "$ROOT/libexec/ichlasstadt/run.sh" "$@"
        ;;
    mount)
        [[ $# -eq 1 ]] || fail_usage "Команда mount не принимает аргументов."
        exec "$ROOT/libexec/ichlasstadt/diskctl.sh" mount
        ;;
    umount)
        [[ $# -eq 1 ]] || fail_usage "Команда umount не принимает аргументов."
        exec "$ROOT/libexec/ichlasstadt/diskctl.sh" umount
        ;;
    stamp)
        shift
        exec "$ROOT/libexec/ichlasstadt/stamp.sh" "$@"
        ;;
    qemu)
        shift
        exec "$ROOT/libexec/ichlasstadt/qemu.sh" "$@"
        ;;
    -h|--help)
        [[ $# -eq 1 ]] || fail_usage "Справка не принимает аргументов."
        usage 0
        ;;
    *)
        fail_usage "Неизвестная команда: $1 (см. init.sh --help)."
        ;;
esac

# 2027-01-01T05:50:15
# sha256: 5b17e5e3c7abb84b38491946770e348e08f51868a0dbdc10c88b88432fa35fc8
