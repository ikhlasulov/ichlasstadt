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
ROOT=$(cd -- "$(dirname -- "$SELF")/../.." && pwd -P) || exit 1
source "$ROOT/usr/libexec/ichlasstadt/common.sh"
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
  portproton [АРГУМЕНТЫ...]
                        запустить PortProtonQt в изолированном окружении
  menu                  открыть меню установленных программ и игр
  ИМЯ [АРГУМЕНТЫ...]    запустить программу или игру из opt/native/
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
        exec "$ROOT/usr/libexec/ichlasstadt/run.sh" "$@"
        ;;
    mount)
        [[ $# -eq 1 ]] || fail_usage "Команда mount не принимает аргументов."
        exec "$ROOT/usr/libexec/ichlasstadt/diskctl.sh" mount
        ;;
    umount)
        [[ $# -eq 1 ]] || fail_usage "Команда umount не принимает аргументов."
        exec "$ROOT/usr/libexec/ichlasstadt/diskctl.sh" umount
        ;;
    stamp)
        shift
        exec "$ROOT/usr/libexec/ichlasstadt/stamp.sh" "$@"
        ;;
    qemu)
        shift
        exec "$ROOT/usr/libexec/ichlasstadt/qemu.sh" "$@"
        ;;
    portproton)
        shift
        exec "$ROOT/usr/libexec/ichlasstadt/portproton.sh" "$@"
        ;;
    menu)
        [[ $# -eq 1 ]] || fail_usage "Команда menu не принимает аргументов."
        exec "$ROOT/usr/libexec/ichlasstadt/menu.sh"
        ;;
    -h|--help)
        [[ $# -eq 1 ]] || fail_usage "Справка не принимает аргументов."
        usage 0
        ;;
    *)
        app=$1
        if [[ "$app" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
            for category in software games; do
                if [[ -f "$ROOT/opt/native/$category/$app/app.conf" ]]; then
                    shift
                    exec "$ROOT/usr/libexec/ichlasstadt/native.sh" "$category" "$app" "$@"
                fi
            done
        fi
        fail_usage "Неизвестная команда: $1 (см. init.sh --help)."
        ;;
esac

# 2027-01-02T17:17:23
# sha256: f7e40c2d4302eac0410b7f30de7f33bea9ca6554e78c489bd2c5c491c9847ba6
