#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
HERE=$(cd -- "$(dirname -- "$SELF")" && pwd -P) || exit 1
ROOT=$(cd -- "$HERE/.." && pwd -P) || exit 1

usage() {
    local status=${1:-2} fd=2
    [[ "$status" == 0 ]] && fd=1
    cat >&"$fd" <<'EOF'
Использование: init.sh [КОМАНДА [АРГУМЕНТЫ...]]
Команды:
  run [-r|--repair]     запустить виртуальную машину (по умолчанию)
  mount                 смонтировать external.raw в mnt/
  umount                размонтировать mnt/ и отсоединить loop-устройство
  stamp [--check]       обновить хэши скриптов (--check — только проверить)
  -h, --help            показать эту справку
EOF
    exit "$status"
}

fail_usage() {
    echo "$1" >&2
    usage
}

case "${1:-run}" in
    run)
        [[ $# -gt 0 ]] && shift
        export ICHLASSTADT_INTERNAL=1
        exec "$ROOT/libexec/ichlasstadt/run.sh" "$@"
        ;;
    mount)
        [[ $# -eq 1 ]] || fail_usage "Команда mount не принимает аргументов."
        exec "$ROOT/bin/diskctl.sh" mount
        ;;
    umount)
        [[ $# -eq 1 ]] || fail_usage "Команда umount не принимает аргументов."
        exec "$ROOT/bin/diskctl.sh" umount
        ;;
    stamp)
        shift
        exec "$ROOT/bin/stamp.sh" "$@"
        ;;
    -h|--help)
        [[ $# -eq 1 ]] || fail_usage "Справка не принимает аргументов."
        usage 0
        ;;
    *)
        fail_usage "Неизвестная команда: $1 (см. init.sh --help)."
        ;;
esac

# 2026-12-31T13:00:59
# sha256: f060eb5e961eb9aee15494fce342c939971605a5480a19b2c8fcd357c5f7f2d7
