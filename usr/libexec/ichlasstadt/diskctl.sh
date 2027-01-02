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
require_cmds flock findmnt lsblk losetup fuser sudo umount id awk grep sleep mkdir cat rm

IMG="$ROOT/var/lib/ichlasstadt/external.raw"
MNT="$ROOT/mnt"
BUNDLE="$ROOT/opt/ntfs-3g"
RUNTIME="${XDG_RUNTIME_DIR:?}/ichlasstadt"
OP_LOCK="$RUNTIME/diskctl.lock"
VM_LOCK="$RUNTIME/diskctl.mount.lock"

NAME=${SELF##*/}

usage() {
    local status=${1:-2} fd=2
    [[ "$status" == 0 ]] && fd=1
    cat >&"$fd" <<EOF
Использование: $NAME КОМАНДА [АРГУМЕНТЫ...]
Команды:
  mount                  смонтировать external.raw в mnt/
  umount                 размонтировать mnt/ и отсоединить loop-устройство
  run КОМАНДА [АРГУМЕНТЫ...]  выполнить КОМАНДУ, удерживая блокировку VM
  -h, --help             показать эту справку
EOF
    exit "$status"
}

ensure_runtime() {
    mkdir -p -- "$RUNTIME" || die "Не удалось создать каталог времени выполнения: $RUNTIME"
}

require_sudo() {
    sudo true || die "Требуются права root через sudo"
}

# OP_LOCK (fd 9) сериализует операции mount/umount. VM_LOCK (fd 8)
# удерживается на время выполнения mount/umount и на всё время команды run;
# пока образ смонтирован, do_run отклоняется проверкой is_mounted.
lock_ops() {
    ensure_runtime
    exec 9>"$OP_LOCK"
    flock -n 9 || die "Выполняется другая операция diskctl"
}

is_mounted() {
    findmnt -rno TARGET "$MNT" >/dev/null 2>&1
}

# PID, держащие образ открытым.
holders() {
    fuser "$IMG" 2>/dev/null || true
}

# Возвращает loop-устройство источника монтирования, только если оно
# использует наш образ. Защищает от размонтирования чужой файловой системы.
loop_for_source() {
    local src=$1 loop backing
    case "$src" in
        /dev/loop[0-9]*p[0-9]*) loop=${src%p*} ;;
        /dev/loop[0-9]*)        loop=$src ;;
        *)                      return 1 ;;
    esac
    backing=$(losetup --noheadings --raw -O BACK-FILE "$loop" 2>/dev/null || true)
    [[ "$backing" == "$IMG" ]] || return 1
    printf '%s\n' "$loop"
}

# Отсоединяет одно loop-устройство с короткими повторами: ntfs-3g/udev могут
# ещё освобождать устройство сразу после размонтирования файловой системы.
# Успех подтверждается повторным запросом списка loop-устройств образа, а не
# кодом возврата losetup: ошибка доступа или транзиентный сбой не должны
# выглядеть как успешное отсоединение.
detach_loop() {
    local loop=$1 _
    local loops l attached
    for _ in {1..30}; do
        if ! loops=$(losetup --noheadings --raw -O NAME -j "$IMG" 2>/dev/null); then
            sleep 0.2
            continue
        fi
        attached=0
        for l in $loops; do
            if [[ "$l" == "$loop" ]]; then
                attached=1
                break
            fi
        done
        if (( ! attached )); then
            return 0
        fi
        if sudo losetup -d "$loop" >/dev/null 2>&1; then
            # Перепроверяем состояние на следующей итерации, не считая успех
            # команды detach доказательством отсоединения.
            continue
        fi
        sleep 0.2
    done
    return 1
}

image_loops() {
    losetup --noheadings -O NAME -j "$IMG" 2>/dev/null || true
}

# Отсоединяет loop-устройства, оставшиеся на образе (сбой, устаревшее состояние).
cleanup_loops() {
    local l loops
    loops=$(image_loops)
    [[ -n "$loops" ]] || return 0
    for l in $loops; do
        detach_loop "$l" || return 1
    done
    return 0
}

has_loops() {
    [[ -n "$(image_loops)" ]]
}

# Портативный ntfs-3g в opt/ntfs-3g: self-contained AppDir с sharun, своим
# glibc, libntfs-3g и интегрированным FUSE. FUSE-монтирование требует прав root,
# поэтому бинарник запускается через sudo.
check_ntfs3g() {
    local app="$BUNDLE/AppRun" lib="$BUNDLE/lib/libntfs-3g.so.89" target libpath
    [[ -x "$app" && -r "$BUNDLE/AppRun.sh" && -x "$BUNDLE/usr/bin/ntfs-3g" &&
       -x "$BUNDLE/shared/usr/bin/ntfs-3g" && -x "$BUNDLE/dash" &&
       -f "$BUNDLE/lib/libc.so.6" &&
       -f "$BUNDLE/lib/ld-linux-x86-64.so.2" ]] ||
        die "Портативный ntfs-3g не найден или неполон: $BUNDLE"
    [[ -L "$lib" ]] ||
        die "В $BUNDLE/lib отсутствует символическая ссылка libntfs-3g.so.89"
    target=$(readlink -f -- "$lib" 2>/dev/null || true)
    [[ -n "$target" && "$target" == "$BUNDLE/lib/"* && -f "$target" ]] ||
        die "Символическая ссылка $lib не указывает на библиотеку внутри бандла"
    [[ -c /dev/fuse ]] ||
        die "Устройство /dev/fuse не найдено (нужен модуль fuse)"
    grep -qw fuse /proc/filesystems ||
        die "Ядро не поддерживает файловую систему fuse (модуль не загружен?)"

    # lib.path создаётся sharun при первом запуске. Генерируем его от имени
    # пользователя до sudo, чтобы файл не остался root-owned.
    libpath="$BUNDLE/lib/lib.path"
    if [[ -e "$libpath" && ! -w "$libpath" ]]; then
        rm -f -- "$libpath" || die "Не удалось удалить устаревший $libpath"
    fi
    "$app" --version >/dev/null 2>&1 ||
        die "Не удалось запустить портативный ntfs-3g (ошибка бандла)"
    require_sudo
    sudo "$app" --version >/dev/null 2>&1 ||
        die "Не удалось запустить портативный ntfs-3g через sudo"
}

attach_loop() {
    local out loop
    if ! out=$(sudo losetup --find --show --partscan "$IMG"); then
        cleanup_loops || true
        die "Не удалось создать loop-устройство для $IMG"
    fi
    read -r loop <<<"$out"
    case "$loop" in
        /dev/loop[0-9]*) ;;
        *)
            cleanup_loops || true
            die "Не удалось определить loop-устройство для $IMG: ${out:-нет вывода}"
            ;;
    esac
    printf '%s\n' "$loop"
}

find_partition() {
    local loop=$1 part _
    for _ in {1..30}; do
        part=$(lsblk -rno PATH,FSTYPE "$loop" 2>/dev/null |
               awk -v self="$loop" '$1 != self && tolower($2) ~ /ntfs/ {print $1; exit}' || true)
        [[ -n "$part" ]] && break
        sleep 0.2
    done
    if [[ -z "$part" ]]; then
        cleanup_loops || true
        die "На $loop не появился раздел NTFS"
    fi
    echo "$part"
}

wait_block_device() {
    local part=$1 _
    for _ in {1..30}; do
        [[ -b "$part" ]] && return 0
        sleep 0.2
    done
    cleanup_loops || true
    die "Устройство раздела $part не появилось"
}

do_mount() {
    local hold loop part src
    if is_mounted; then
        src=$(findmnt -rno SOURCE "$MNT" 2>/dev/null || true)
        if loop_for_source "$src" >/dev/null; then
            echo "Уже смонтировано: $MNT ($src)"
            exit 0
        fi
        die "$MNT уже смонтировано из неожиданного источника: ${src:-неизвестно}"
    fi

    # Удерживаем VM_LOCK (fd 8) на время подготовки и монтирования. После
    # возврата блокировка освобождается; смонтированное состояние защищается
    # проверкой is_mounted в do_run и блокировкой VM_LOCK в do_umount.
    ensure_runtime
    exec 8>"$VM_LOCK"
    flock -n 8 || die "external.raw уже смонтирован или виртуальная машина запущена"

    hold=$(holders)
    [[ -z "$hold" ]] || die "Образ диска используется PID: $hold (запущена ли VM?)"

    check_ntfs3g

    if has_loops; then
        cleanup_loops || die "Не удалось отсоединить устаревшее loop-устройство для $IMG (его использует VM?)"
    fi

    loop=$(attach_loop)
    part=$(find_partition "$loop")
    wait_block_device "$part"

    if ! mkdir -p -- "$MNT"; then
        cleanup_loops || true
        die "Не удалось создать точку монтирования $MNT"
    fi
    # Запуск от root нужен для FUSE-монтирования; uid/gid и allow_other
    # сохраняют доступ пользователя к mnt/. Явно закрываем дескрипторы
    # блокировок, чтобы процесс ntfs-3g их не унаследовал.
    if ! sudo "$BUNDLE/AppRun" \
        -o "uid=$(id -u),gid=$(id -g),allow_other" \
        "$part" "$MNT" 9>&- 8>&-; then
        if is_mounted; then
            sudo umount "$MNT" >/dev/null 2>&1 || true
        fi
        cleanup_loops || true
        die "Монтирование не удалось (см. ошибку выше)"
    fi
    if ! is_mounted; then
        cleanup_loops || true
        die "Проверка монтирования не удалась: $MNT не появился в списке смонтированных"
    fi

    echo "Смонтировано: $MNT ($part)"
}

do_umount() {
    ensure_runtime
    exec 8>"$VM_LOCK"
    flock -n 8 || die "external.raw используется запущенной VM или другой операцией"
    if ! is_mounted; then
        if has_loops; then
            local hold
            hold=$(holders)
            [[ -z "$hold" ]] || die "Образ диска используется PID: $hold (запущена ли VM?)"
            require_sudo
            cleanup_loops || die "Не удалось отсоединить устаревшие loop-устройства для $IMG"
        fi
        echo "Не смонтировано"
        exit 0
    fi

    local hold src loop
    hold=$(holders)
    [[ -z "$hold" ]] || die "Образ диска используется PID: $hold (запущена ли VM?)"

    src=$(findmnt -rno SOURCE "$MNT") || die "Не удалось определить источник $MNT"
    loop=$(loop_for_source "$src") ||
        die "Отказ размонтировать неожиданный источник '$src' в $MNT"

    require_sudo
    if ! sudo umount "$MNT"; then
        die "Размонтирование не удалось: что-то использует $MNT"
    fi
    if is_mounted; then
        die "$MNT всё ещё смонтирован"
    fi

    detach_loop "$loop" ||
        die "Размонтировано, но $loop не удалось отсоединить. Запустите './init.sh umount' ещё раз."
    if has_loops; then
        cleanup_loops ||
            die "Размонтировано, но остались loop-устройства для $IMG; запустите './init.sh umount' ещё раз."
    fi

    echo "Размонтировано: $MNT"
}

# Захватывает блокировку монтирования/VM и выполняет команду. run.sh
# использует это для запуска QEMU: пока QEMU работает, diskctl mount не трогает
# external.raw.
do_run() {
    ensure_runtime
    exec 8>"$VM_LOCK"
    flock -n 8 || die "external.raw смонтирован или запущена другая VM"
    if is_mounted; then
        die "external.raw смонтирован в $MNT"
    fi
    if has_loops; then
        require_sudo
        cleanup_loops ||
            die "Не удалось отсоединить устаревшие loop-устройства для $IMG (его использует VM?)"
    fi
    if fuser "$IMG" >/dev/null 2>&1; then
        die "Образ диска используется другим процессом: $IMG"
    fi
    exec "$@"
}

[[ $# -ge 1 ]] || usage
op=
case "$1" in
    mount)      [[ $# -eq 1 ]] || usage; op=mount  ;;
    umount)     [[ $# -eq 1 ]] || usage; op=umount ;;
    run)        shift; [[ $# -gt 0 ]] || usage; op=run ;;
    -h|--help)  [[ $# -eq 1 ]] || usage; usage 0 ;;
    *)          usage ;;
esac
case "$op" in
    mount)  lock_ops; do_mount  ;;
    umount) lock_ops; do_umount ;;
    run)    do_run "$@" ;;
esac

# 2027-01-02T17:17:23
# sha256: 1f0e3709c9e4bab7d06e7b925ee3e80f07089362ecced1573e1ac5b98749b091
