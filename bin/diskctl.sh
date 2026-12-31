#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/.." && pwd -P) || exit 1

IMG="$ROOT/var/lib/ichlasstadt/external.raw"
MNT="$ROOT/mnt"
BUNDLE="$ROOT/var/cache/ichlasstadt/ntfs-3g"
SETUID="/usr/local/bin/ntfs-3g"
LIBDIR="/usr/local/lib64"
LDCONF="/etc/ld.so.conf.d/zz-ichlasstadt-usrlocal64.conf"
RUNTIME="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/ichlasstadt"
OP_LOCK="$RUNTIME/diskctl.lock"
VM_LOCK="$RUNTIME/diskctl.mount.lock"

NAME=${SELF##*/}
NTFS3G=""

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

die() {
    echo "diskctl: $*" >&2
    exit 1
}

need() {
    command -v "$1" >/dev/null 2>&1 || die "Не найдена обязательная команда: $1"
}

check_tools() {
    local c
    for c in flock findmnt lsblk losetup udisksctl sed awk stat readlink basename cat grep tr sleep mkdir head rm; do
        need "$c"
    done
    if ! command -v fuser >/dev/null 2>&1 && ! command -v pgrep >/dev/null 2>&1; then
        die "Нужна одна из команд fuser или pgrep"
    fi
}

ensure_runtime() {
    mkdir -p -- "$RUNTIME" || die "Не удалось создать каталог времени выполнения: $RUNTIME"
}

# Сериализуем операции mount/umount. Отдельная блокировка VM_LOCK (fd 8)
# удерживается всё время жизни монтирования или VM и обеспечивает взаимное
# исключение.
lock_ops() {
    ensure_runtime
    exec 9>"$OP_LOCK"
    flock -n 9 || die "Выполняется другая операция diskctl"
}

is_mounted() {
    findmnt -rno TARGET "$MNT" >/dev/null 2>&1
}

# PID, держащие образ открытым, кроме вспомогательного ntfs-3g нашего монтирования.
holders() {
    local pid comm cmd pids mounted=0
    if is_mounted; then
        mounted=1
    fi
    if command -v fuser >/dev/null 2>&1; then
        pids=$(fuser "$IMG" 2>/dev/null || true)
    else
        pids=$(pgrep -f -- "$IMG" || true)
    fi
    for pid in $pids; do
        comm=$(cat "/proc/$pid/comm" 2>/dev/null || true)
        if [[ "$comm" == ntfs-3g && $mounted -eq 1 ]]; then
            cmd=$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null || true)
            if grep -Fxq -- "$MNT" <<<"$cmd"; then
                continue
            fi
        fi
        echo "$pid"
    done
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
detach_loop() {
    local loop=$1 _
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        if ! losetup "$loop" >/dev/null 2>&1; then
            return 0
        fi
        if udisksctl loop-delete -b "$loop" >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.2
    done
    return 1
}

# Отсоединяет loop-устройства, оставшиеся на образе (сбой, устаревшее состояние).
cleanup_loops() {
    local l loops
    loops=$(losetup --noheadings -O NAME -j "$IMG" 2>/dev/null || true)
    [[ -n "$loops" ]] || return 0
    for l in $loops; do
        detach_loop "$l" || return 1
    done
    return 0
}

bundle_lib() {
    local f
    for f in "$BUNDLE"/usr/lib64/libntfs-3g.so.*; do
        if [[ -f "$f" && ! -L "$f" ]]; then
            printf '%s\n' "$f"
            return 0
        fi
    done
    return 1
}

bundle_soname() {
    local f
    for f in "$BUNDLE"/usr/lib64/libntfs-3g.so.*; do
        if [[ -L "$f" ]]; then
            basename -- "$f"
            return 0
        fi
    done
    return 1
}

# Однократная загрузка и распаковка ntfs-3g в кэш-каталог.
# Весь вывод прогресса идёт в stderr: stdout ensure_ntfs3g перехватывается
# как путь к бинарнику ntfs-3g.
ensure_bundle() {
    local c rpm
    for c in dnf rpm2cpio cpio; do
        need "$c"
    done
    mkdir -p -- "$BUNDLE/rpm"
    echo "diskctl: загрузка пользовательского ntfs-3g в $BUNDLE ..." >&2
    if ! dnf download --destdir "$BUNDLE/rpm" ntfs-3g ntfs-3g-libs >&2; then
        if compgen -G "$BUNDLE/rpm/ntfs-3g-[0-9]*.rpm" >/dev/null &&
           compgen -G "$BUNDLE/rpm/ntfs-3g-libs-[0-9]*.rpm" >/dev/null; then
            echo "diskctl: не удалось скачать; используем кэшированные RPM в $BUNDLE/rpm" >&2
        else
            die "Не удалось скачать RPM ntfs-3g (включён ли репозиторий EPEL?)"
        fi
    fi
    ( cd "$BUNDLE" && rm -rf -- usr ) ||
        die "Не удалось очистить $BUNDLE/usr"
    for rpm in "$BUNDLE"/rpm/ntfs-3g*.rpm; do
        [[ -e "$rpm" ]] || die "RPM ntfs-3g не найдены в $BUNDLE/rpm"
        ( cd "$BUNDLE" && rpm2cpio "$rpm" | cpio -idm --quiet >&2 ) ||
            die "Не удалось распаковать $rpm"
    done
    [[ -x "$BUNDLE/usr/bin/ntfs-3g" ]] ||
        die "$BUNDLE/rpm распакован, но ntfs-3g отсутствует"
    [[ -n "$(bundle_lib || true)" ]] ||
        die "$BUNDLE/rpm распакован, но libntfs-3g отсутствует"
}

# Для монтирования без root-прав нужен ntfs-3g с setuid-root (Tuxera FAQ
# #unprivileged): устройство открывается с правами пользователя, а монтирование
# выполняется от root.
ntfs_ok() {
    local bin=$1
    [[ -x "$bin" && -u "$bin" ]] || return 1
    [[ "$(stat -c '%u' -- "$bin" 2>/dev/null || true)" == 0 ]] || return 1
    "$bin" --version >/dev/null 2>&1
}

ensure_ntfs3g() {
    local sys lib soname target targetbase
    if ntfs_ok "$SETUID"; then
        echo "$SETUID"
        return 0
    fi
    sys=$(command -v ntfs-3g || true)
    if [[ -n "$sys" ]] && ntfs_ok "$sys"; then
        echo "$sys"
        return 0
    fi
    if [[ ! -x "$BUNDLE/usr/bin/ntfs-3g" ]] ||
       [[ -z "$(bundle_lib || true)" ]] ||
       [[ -z "$(bundle_soname || true)" ]]; then
        ensure_bundle
    fi
    lib=$(bundle_lib) || die "Не удалось найти libntfs-3g в $BUNDLE/usr/lib64"
    soname=$(bundle_soname) || die "Не удалось найти soname libntfs-3g в $BUNDLE/usr/lib64"
    target=$(readlink -f -- "$BUNDLE/usr/lib64/$soname") ||
        die "Не удалось разрешить $BUNDLE/usr/lib64/$soname"
    [[ -f "$target" ]] || die "Битая символическая ссылка libntfs-3g: $BUNDLE/usr/lib64/$soname"
    targetbase=$(basename -- "$target")
    need sudo
    if sudo -n install -D -o root -g root -m 4755 "$BUNDLE/usr/bin/ntfs-3g" "$SETUID" &&
       sudo -n install -D -o root -g root -m 0644 "$lib" "$LIBDIR/$targetbase" &&
       sudo -n ln -sf "$targetbase" "$LIBDIR/$soname" &&
       printf '/usr/local/lib64\n' | sudo -n tee "$LDCONF" >/dev/null &&
       sudo -n ldconfig; then
        ntfs_ok "$SETUID" ||
            die "$SETUID установлен, но не запускается (проблема с библиотекой?)"
        echo "$SETUID"
        return 0
    fi
    die "Для монтирования без root-прав нужен ntfs-3g с setuid-root. Выполните:
  sudo install -D -o root -g root -m 4755 '$BUNDLE/usr/bin/ntfs-3g' '$SETUID'
  sudo install -D -o root -g root -m 0644 '$lib' '$LIBDIR/$targetbase'
  sudo ln -sf '$targetbase' '$LIBDIR/$soname'
  printf '/usr/local/lib64\\n' | sudo tee '$LDCONF'
  sudo ldconfig"
}

attach_loop() {
    local out loop
    if ! out=$(udisksctl loop-setup -f "$IMG"); then
        cleanup_loops || true
        die "Не удалось создать loop-устройство: $out"
    fi
    loop=$(sed -n 's/.*\(\/dev\/loop[0-9]\+\).*/\1/p' <<<"$out" | head -n 1 || true)
    if [[ -z "$loop" ]]; then
        cleanup_loops || true
        die "Не удалось определить loop-устройство для $IMG"
    fi
    echo "$loop"
}

find_partition() {
    local loop=$1 part _
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        part=$(lsblk -rno PATH,FSTYPE "$loop" 2>/dev/null |
               awk -v self="$loop" '$1 != self && tolower($2) ~ /ntfs/ {print $1; exit}' || true)
        [[ -n "$part" ]] ||
            part=$(lsblk -rno PATH,FSTYPE "$loop" 2>/dev/null |
                   awk -v self="$loop" '$1 != self && $2 != "" {print $1; exit}' || true)
        [[ -n "$part" ]] && break
        sleep 0.3
    done
    if [[ -z "$part" ]]; then
        cleanup_loops || true
        die "На $loop не появился раздел"
    fi
    echo "$part"
}

# Пользователю нужен доступ на чтение/запись к разделу (группа disk). В сеансе,
# открытом до "usermod -aG disk", группа получается через sg.
check_part_access() {
    local part=$1 _
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        [[ -r "$part" && -w "$part" ]] && break
        sleep 0.3
    done
    if [[ -r "$part" && -w "$part" ]]; then
        return 0
    elif command -v sg >/dev/null 2>&1 && sg disk -c true 2>/dev/null; then
        echo "sg disk"
        return 0
    else
        cleanup_loops || true
        die "Нет доступа к $part. Выполните один раз: sudo usermod -aG disk $(id -un), затем перезайдите"
    fi
}

do_mount() {
    local hold loop part sg_cmd mount_cmd src
    if is_mounted; then
        src=$(findmnt -rno SOURCE "$MNT" 2>/dev/null || true)
        if loop_for_source "$src" >/dev/null; then
            echo "Уже смонтировано: $MNT ($src)"
            exit 0
        fi
        die "$MNT уже смонтировано из неожиданного источника: ${src:-неизвестно}"
    fi

    # Удерживаем VM_LOCK (fd 8) всё время монтирования: ntfs-3g наследует
    # его, поэтому VM не запустится, пока файловая система не размонтирована.
    ensure_runtime
    exec 8>"$VM_LOCK"
    flock -n 8 || die "external.raw уже смонтирован или виртуальная машина запущена"

    hold=$(holders)
    [[ -z "$hold" ]] || die "Образ диска используется PID: $hold (запущена ли VM?)"

    if losetup --noheadings -O NAME -j "$IMG" 2>/dev/null | grep -q .; then
        cleanup_loops || die "Не удалось отсоединить устаревшее loop-устройство для $IMG (его использует VM?)"
    fi

    NTFS3G=$(ensure_ntfs3g)

    loop=$(attach_loop)
    part=$(find_partition "$loop")
    sg_cmd=$(check_part_access "$part")

    mount_cmd=$(printf '%q ' "$NTFS3G" "$part" "$MNT")
    if ! mkdir -p -- "$MNT"; then
        cleanup_loops || true
        die "Не удалось создать точку монтирования $MNT"
    fi
    # Закрываем короткую блокировку операции (fd 9) в дочернем ntfs-3g, но
    # оставляем наследование fd 8 (VM_LOCK), чтобы монтирование оставалось
    # защищённым.
    if [[ -z "$sg_cmd" ]]; then
        if ! "$NTFS3G" "$part" "$MNT" 9>&-; then
            cleanup_loops || true
            die "Монтирование не удалось (см. ошибку выше)"
        fi
    else
        if ! $sg_cmd -c "$mount_cmd 9>&-"; then
            cleanup_loops || true
            die "Монтирование не удалось (см. ошибку выше)"
        fi
    fi
    if ! is_mounted; then
        cleanup_loops || true
        die "Проверка монтирования не удалась: $MNT не появился в списке смонтированных"
    fi

    echo "Смонтировано: $MNT ($part)"
}

do_umount() {
    ensure_runtime
    if ! is_mounted; then
        exec 8>"$VM_LOCK"
        flock -n 8 || die "Виртуальная машина запущена; не трогаем loop-устройства для $IMG"
        cleanup_loops || die "Не удалось отсоединить устаревшие loop-устройства для $IMG"
        echo "Не смонтировано"
        exit 0
    fi

    local hold src loop fm
    hold=$(holders)
    [[ -z "$hold" ]] || die "Образ диска используется PID: $hold (запущена ли VM?)"

    src=$(findmnt -rno SOURCE "$MNT") || die "Не удалось определить источник $MNT"
    loop=$(loop_for_source "$src") ||
        die "Отказ размонтировать неожиданный источник '$src' в $MNT"

    fm=$(command -v fusermount || command -v fusermount3) ||
        die "Не найдены ни fusermount, ни fusermount3"
    if ! "$fm" -u "$MNT"; then
        die "Размонтирование не удалось: что-то использует $MNT"
    fi
    if is_mounted; then
        die "$MNT всё ещё смонтирован"
    fi

    detach_loop "$loop" ||
        die "Размонтировано, но $loop не удалось отсоединить. Запустите '$NAME umount' ещё раз."

    echo "Размонтировано: $MNT"
}

# Захватывает блокировку монтирования/VM и выполняет команду. run.sh
# использует это для запуска QEMU: пока QEMU работает, diskctl mount не трогает
# external.raw.
do_run() {
    [[ $# -gt 0 ]] || usage
    need flock
    ensure_runtime
    exec 8>"$VM_LOCK"
    flock -n 8 || die "external.raw смонтирован или запущена другая VM"
    if command -v findmnt >/dev/null 2>&1 && is_mounted; then
        die "external.raw смонтирован в $MNT"
    fi
    if command -v fuser >/dev/null 2>&1 && fuser "$IMG" >/dev/null 2>&1; then
        die "Образ диска используется другим процессом: $IMG"
    fi
    exec "$@"
}

[[ $# -ge 1 ]] || usage
case "$1" in
    mount)      [[ $# -eq 1 ]] || usage; op=mount  ;;
    umount)     [[ $# -eq 1 ]] || usage; op=umount ;;
    run)        shift; do_run "$@" ;;
    -h|--help)  [[ $# -eq 1 ]] || usage; usage 0 ;;
    *)          usage ;;
esac
check_tools
lock_ops
case "$op" in
    mount)  do_mount  ;;
    umount) do_umount ;;
esac

# 2026-12-31T13:00:59
# sha256: 78f00caecb1a2246aa058e5b7a79c4d03a92b98766334e622780d19292fc196b
