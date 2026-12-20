#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")" && pwd -P) || exit 1

IMG="$ROOT/volumes/external.raw"
MNT="$ROOT/shared"
BUNDLE="$ROOT/.ntfs-3g"
SETUID="/usr/local/bin/ntfs-3g"
LIBDIR="/usr/local/lib64"
LDCONF="/etc/ld.so.conf.d/zz-ichlasstadt-usrlocal64.conf"
VM_LOCK="$ROOT/.diskctl.mount.lock"

NTFS3G=""

usage() {
    echo "Usage: $SELF {-m|--mount|-u|--umount}" >&2
    echo "       $SELF vm COMMAND [ARGS...]" >&2
    exit 2
}

die() {
    echo "diskctl: $*" >&2
    exit 1
}

need() {
    command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

check_tools() {
    local c
    for c in flock findmnt lsblk losetup udisksctl sed awk stat readlink basename cat grep tr sleep mkdir head rm; do
        need "$c"
    done
    if ! command -v fuser >/dev/null 2>&1 && ! command -v pgrep >/dev/null 2>&1; then
        die "Either fuser or pgrep is required"
    fi
}

# Serialize mount/umount operations. The separate VM_LOCK (fd 8) is held for
# the whole lifetime of the mount or the VM and provides mutual exclusion.
lock_ops() {
    exec 9>"$ROOT/.diskctl.lock"
    flock -n 9 || die "Another diskctl operation is in progress"
}

is_mounted() {
    findmnt -rno TARGET "$MNT" >/dev/null 2>&1
}

# Return the loop device backing the mount source, but only if that loop is
# backed by our image. Guards against unmounting an unrelated filesystem.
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

# PIDs holding the image open, excluding the ntfs-3g helper of our own mount.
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

# Detach one loop device, retrying briefly because ntfs-3g/udev may still be
# tearing down the device when the filesystem has just been unmounted.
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

# Detach loop devices left attached to the image (crashed run, stale state).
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

# One-time download and unpack of ntfs-3g into the project directory.
# All progress must go to stderr: ensure_ntfs3g's stdout is captured as the
# path of the ntfs-3g binary.
ensure_bundle() {
    local c rpm
    for c in dnf rpm2cpio cpio; do
        need "$c"
    done
    mkdir -p -- "$BUNDLE/rpm"
    echo "diskctl: bootstrapping user-space ntfs-3g into $BUNDLE ..." >&2
    if ! dnf download --destdir "$BUNDLE/rpm" ntfs-3g ntfs-3g-libs >&2; then
        if compgen -G "$BUNDLE/rpm/ntfs-3g-[0-9]*.rpm" >/dev/null &&
           compgen -G "$BUNDLE/rpm/ntfs-3g-libs-[0-9]*.rpm" >/dev/null; then
            echo "diskctl: download failed; using cached RPMs in $BUNDLE/rpm" >&2
        else
            die "Cannot download ntfs-3g RPMs (is the EPEL repository enabled?)"
        fi
    fi
    ( cd "$BUNDLE" && rm -rf -- usr ) ||
        die "Cannot clean $BUNDLE/usr"
    for rpm in "$BUNDLE"/rpm/ntfs-3g*.rpm; do
        [[ -e "$rpm" ]] || die "ntfs-3g RPMs not found in $BUNDLE/rpm"
        ( cd "$BUNDLE" && rpm2cpio "$rpm" | cpio -idm --quiet >&2 ) ||
            die "Cannot unpack $rpm"
    done
    [[ -x "$BUNDLE/usr/bin/ntfs-3g" ]] ||
        die "Unpacked $BUNDLE/rpm, but ntfs-3g is missing"
    [[ -n "$(bundle_lib || true)" ]] ||
        die "Unpacked $BUNDLE/rpm, but libntfs-3g is missing"
}

# A setuid-root ntfs-3g is required for unprivileged mounting (Tuxera FAQ
# #unprivileged): the device is opened with user rights, the mount with root.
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
    lib=$(bundle_lib) || die "Cannot find libntfs-3g in $BUNDLE/usr/lib64"
    soname=$(bundle_soname) || die "Cannot find the libntfs-3g soname in $BUNDLE/usr/lib64"
    target=$(readlink -f -- "$BUNDLE/usr/lib64/$soname") ||
        die "Cannot resolve $BUNDLE/usr/lib64/$soname"
    [[ -f "$target" ]] || die "Broken libntfs-3g symlink: $BUNDLE/usr/lib64/$soname"
    targetbase=$(basename -- "$target")
    need sudo
    if sudo -n install -D -o root -g root -m 4755 "$BUNDLE/usr/bin/ntfs-3g" "$SETUID" &&
       sudo -n install -D -o root -g root -m 0644 "$lib" "$LIBDIR/$targetbase" &&
       sudo -n ln -sf "$targetbase" "$LIBDIR/$soname" &&
       printf '/usr/local/lib64\n' | sudo -n tee "$LDCONF" >/dev/null &&
       sudo -n ldconfig; then
        ntfs_ok "$SETUID" ||
            die "Installed $SETUID, but it cannot be executed (library problem?)"
        echo "$SETUID"
        return 0
    fi
    die "A setuid ntfs-3g is required for unprivileged mounting. Run:
  sudo install -D -o root -g root -m 4755 '$BUNDLE/usr/bin/ntfs-3g' '$SETUID'
  sudo install -D -o root -g root -m 0644 '$lib' '$LIBDIR/$targetbase'
  sudo ln -sf '$targetbase' '$LIBDIR/$soname'
  printf '/usr/local/lib64\\n' | sudo tee '$LDCONF'
  sudo ldconfig"
}

# Acquire the mount/VM lock and exec a command. init.sh uses this to launch
# QEMU: while QEMU runs, diskctl -m refuses to touch external.raw.
do_vm() {
    [[ $# -gt 0 ]] || die "Usage: $SELF vm COMMAND [ARGS...]"
    need flock
    exec 8>"$VM_LOCK"
    flock -n 8 || die "external.raw is mounted or another VM is running"
    if command -v findmnt >/dev/null 2>&1 && is_mounted; then
        die "external.raw is mounted at $MNT"
    fi
    if command -v fuser >/dev/null 2>&1 && fuser "$IMG" >/dev/null 2>&1; then
        die "Disk image is in use by another process: $IMG"
    fi
    exec "$@"
}

do_mount() {
    local hold loop part out sg_cmd mount_cmd src
    if is_mounted; then
        src=$(findmnt -rno SOURCE "$MNT" 2>/dev/null || true)
        if loop_for_source "$src" >/dev/null; then
            echo "Already mounted: $MNT ($src)"
            exit 0
        fi
        die "$MNT is already mounted from an unexpected source: ${src:-unknown}"
    fi

    # Hold VM_LOCK (fd 8) for the lifetime of the mount: ntfs-3g inherits
    # it, so a VM cannot start until the filesystem is unmounted.
    exec 8>"$VM_LOCK"
    flock -n 8 || die "external.raw is already mounted or the VM is running"

    hold=$(holders)
    [[ -z "$hold" ]] || die "Disk image is in use by PID(s): $hold (is the VM running?)"

    if losetup --noheadings -O NAME -j "$IMG" 2>/dev/null | grep -q .; then
        cleanup_loops || die "A stale loop device for $IMG cannot be detached (is the VM using it?)"
    fi

    NTFS3G=$(ensure_ntfs3g)

    if ! out=$(udisksctl loop-setup -f "$IMG"); then
        cleanup_loops || true
        die "Cannot set up a loop device: $out"
    fi
    loop=$(sed -n 's/.*\(\/dev\/loop[0-9]\+\).*/\1/p' <<<"$out" | head -n 1 || true)
    if [[ -z "$loop" ]]; then
        cleanup_loops || true
        die "Cannot determine the loop device for $IMG"
    fi

    part=""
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
        die "No partition appeared on $loop"
    fi

    # The user needs rw access to the partition device (disk group). In a
    # session started before "usermod -aG disk" the group is acquired via sg.
    sg_cmd=""
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        [[ -r "$part" && -w "$part" ]] && break
        sleep 0.3
    done
    if [[ -r "$part" && -w "$part" ]]; then
        :
    elif command -v sg >/dev/null 2>&1 && sg disk -c true 2>/dev/null; then
        sg_cmd="sg disk"
    else
        cleanup_loops || true
        die "No access to $part. Run once: sudo usermod -aG disk $(id -un), then re-login"
    fi

    mount_cmd=$(printf '%q ' "$NTFS3G" "$part" "$MNT")
    if ! mkdir -p -- "$MNT"; then
        cleanup_loops || true
        die "Cannot create mount point $MNT"
    fi
    # Close the short-lived operation lock (fd 9) in the ntfs-3g child, but
    # let it inherit fd 8 (VM_LOCK) so the mount stays protected.
    if [[ -z "$sg_cmd" ]]; then
        if ! "$NTFS3G" "$part" "$MNT" 9>&-; then
            cleanup_loops || true
            die "Mount failed (see the error above)"
        fi
    else
        if ! $sg_cmd -c "$mount_cmd 9>&-"; then
            cleanup_loops || true
            die "Mount failed (see the error above)"
        fi
    fi
    if ! is_mounted; then
        cleanup_loops || true
        die "Mount verification failed"
    fi

    echo "Mounted: $MNT ($part)"
}

do_umount() {
    if ! is_mounted; then
        exec 8>"$VM_LOCK"
        flock -n 8 || die "The VM is running; refusing to touch loop devices for $IMG"
        cleanup_loops || die "Cannot detach stale loop device(s) for $IMG"
        echo "Not mounted"
        exit 0
    fi

    local hold src loop fm
    hold=$(holders)
    [[ -z "$hold" ]] || die "Disk image is in use by PID(s): $hold (is the VM running?)"

    src=$(findmnt -rno SOURCE "$MNT") || die "Cannot resolve the source of $MNT"
    loop=$(loop_for_source "$src") ||
        die "Refusing to unmount unexpected source '$src' at $MNT"

    fm=$(command -v fusermount || command -v fusermount3) ||
        die "Neither fusermount nor fusermount3 found"
    if ! "$fm" -u "$MNT"; then
        die "Unmount failed: something is using $MNT"
    fi
    if is_mounted; then
        die "$MNT is still mounted"
    fi

    detach_loop "$loop" ||
        die "Unmounted, but $loop could not be detached. Run '$SELF -u' again."

    echo "Unmounted: $MNT"
}

[[ $# -ge 1 ]] || usage
if [[ "$1" == vm ]]; then
    shift
    do_vm "$@"
fi
[[ $# -eq 1 ]] || usage
case "$1" in
    -m|--mount)  op=mount  ;;
    -u|--umount) op=umount ;;
    *)           usage ;;
esac
check_tools
lock_ops
case "$op" in
    mount)  do_mount  ;;
    umount) do_umount ;;
esac

# 2026-12-20T03:51:47
# sha256: 7edc54e9d3ad9630983c0c6cd084bcaf9919e771888776481e83cf4650bc572d
