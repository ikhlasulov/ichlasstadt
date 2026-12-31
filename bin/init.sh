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
  stamp [-c|--check]    обновить хэши скриптов (-c/--check — только проверить)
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

# 2026-12-31T22:59:29
# sha256: 63fdfef1f6f3374754f70eafbfc5899a66fef48e91cd02516120d89f53a2d8ed
