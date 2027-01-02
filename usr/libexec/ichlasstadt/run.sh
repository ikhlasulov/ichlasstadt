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
# taskset проверяется заранее, хотя привязку выполняет pin-vcpu.sh:
# без него запуск VM должен завершаться ошибкой, а не пропускать привязку.
require_cmds taskset flock mkdir sleep env

REPAIR=0
for arg in "$@"; do
    case "$arg" in
        -r|--repair) REPAIR=1 ;;
        *)
            echo "Неизвестный аргумент: $arg" >&2
            echo "Использование: ./init.sh run [-r|--repair]" >&2
            exit 2
            ;;
    esac
done

QEMU="$ROOT/usr/libexec/ichlasstadt/qemu.sh"
DISKCTL="$ROOT/usr/libexec/ichlasstadt/diskctl.sh"
OVMF="$ROOT/usr/libexec/ichlasstadt/ovmf.sh"
PIN_VCPU="$ROOT/usr/libexec/ichlasstadt/pin-vcpu.sh"
ISO="$ROOT/usr/share/ichlasstadt/images/install.iso"
VIRTIO_ISO="$ROOT/usr/share/ichlasstadt/images/virtio.iso"
IMG="$ROOT/var/lib/ichlasstadt/internal.raw"
EXT="$ROOT/var/lib/ichlasstadt/external.raw"
OVMF_CODE="$ROOT/usr/share/ichlasstadt/uefi/OVMF_CODE.fd"
OVMF_VARS_ORIG="$ROOT/usr/share/ichlasstadt/uefi/OVMF_VARS.orig.fd"
OVMF_VARS="$ROOT/var/lib/ichlasstadt/OVMF_VARS.fd"
RUNTIME="${XDG_RUNTIME_DIR:?}/ichlasstadt"
export ISO VIRTIO_ISO IMG EXT OVMF_CODE OVMF_VARS_ORIG REPAIR

"$ROOT/usr/libexec/ichlasstadt/verify.sh"

# Не даём двум одновременным запускам перезаписывать общий OVMF_VARS.fd и
# готовить снимок, пока работает предыдущая VM.
mkdir -p -- "$RUNTIME" || die "Не удалось создать каталог времени выполнения: $RUNTIME"
exec 7>"$RUNTIME/run.lock"
flock -n 7 || die "Виртуальная машина уже запущена"

# Подготовка NVRAM и правила KWin отложены до qemu.sh: он вызывается
# diskctl.sh run уже после проверок, поэтому отклонённый запуск их не меняет.
export ICHLASSTADT_VM_LAUNCH=1

HOST=$("$ROOT/usr/libexec/ichlasstadt/detect.sh")
mapfile -t HOST_LINES <<< "$HOST"
(( ${#HOST_LINES[@]} == 3 )) || die "detect.sh вернул неожиданный результат"
read -r XRES YRES <<< "${HOST_LINES[0]}" || die "detect.sh вернул неожиданный результат"
IFS=$'\t' read -r VM_CORES VM_THREADS VM_PIN_CPUS CPU_MODEL CPU_ARCH <<< "${HOST_LINES[1]}" ||
    die "detect.sh вернул неожиданный результат"
FREQ=${HOST_LINES[2]}
[[ "$XRES" =~ ^[0-9]+$ && "$YRES" =~ ^[0-9]+$ &&
   "$VM_CORES" =~ ^[0-9]+$ && "$VM_THREADS" =~ ^[0-9]+$ &&
   "$VM_CORES" -gt 0 && "$VM_THREADS" -gt 0 &&
   -n "$VM_PIN_CPUS" && -n "$CPU_MODEL" && -n "$CPU_ARCH" && -n "$FREQ" ]] ||
    die "detect.sh вернул некорректные данные"
VM_VCPUS=$(( VM_CORES * VM_THREADS ))

# Если экран хоста шире 1280 и выше 800, запускаем окно с ограничением
# разрешения гостя до 1280x800. Иначе открываем полноэкранный режим в нативном
# разрешении.
WINDOW_XRES=1280
WINDOW_YRES=800
if (( XRES > WINDOW_XRES && YRES > WINDOW_YRES )); then
    VGA_XRES=$WINDOW_XRES
    VGA_YRES=$WINDOW_YRES
    SDL_FULLSCREEN=off
else
    VGA_XRES=$XRES
    VGA_YRES=$YRES
    SDL_FULLSCREEN=on
fi

unset ICHLASSTADT_KWIN
if [[ "$SDL_FULLSCREEN" == off ]]; then
    export ICHLASSTADT_KWIN="${VGA_XRES}x${VGA_YRES}"
else
    export ICHLASSTADT_KWIN=remove
fi

# Резервируем тройной буфер кадра 32 бита на пиксель под выбранное разрешение
# VGA и округляем вверх до степени двойки.
VGAMEM_BYTES=$(( VGA_XRES * VGA_YRES * 4 * 3 ))
VGAMEM_MB=1
while (( VGAMEM_MB * 1048576 < VGAMEM_BYTES )); do
    VGAMEM_MB=$(( VGAMEM_MB * 2 ))
done

# ОЗУ гостя — наибольшая степень двойки в МиБ, строго меньшая половины
# общего объёма ОЗУ хоста. Так при 4 ГиБ хост отдаёт 1 ГиБ, при 8 ГиБ — 2 ГиБ,
# при 16 ГиБ — 4 ГиБ; остальная память остаётся хосту.
detect_ram_mb() {
    local key value mem_kib="" mem_mib guest_mib
    while read -r key value _; do
        if [[ "$key" == "MemTotal:" ]]; then
            mem_kib=$value
            break
        fi
    done < /proc/meminfo
    [[ "$mem_kib" =~ ^[0-9]+$ && "$mem_kib" -gt 0 ]] ||
        die "Не удалось определить объём ОЗУ хоста"
    mem_mib=$(( mem_kib / 1024 ))
    guest_mib=512
    while (( guest_mib * 4 < mem_mib )); do
        guest_mib=$(( guest_mib * 2 ))
    done
    (( guest_mib * 2 < mem_mib )) ||
        die "Недостаточно ОЗУ хоста для запуска виртуальной машины"
    printf '%s\n' "$guest_mib"
}
VM_RAM_MB=$(detect_ram_mb)

CD_DRIVE=()
CD_DEVICE=()
HD0_DEVICE=(-device virtio-blk-pci,drive=hd0,bus=pcie.0,addr=3,bootindex=1)
HD1_DEVICE=(-device virtio-blk-pci,drive=hd1,bus=pcie.0,addr=4)
if [[ "$REPAIR" == 1 ]]; then
    CD_DRIVE=(
        -drive id=cd0,file="$ISO",format=raw,if=none,media=cdrom,readonly=on
        -drive id=cd1,file="$VIRTIO_ISO",format=raw,if=none,media=cdrom,readonly=on
    )
    CD_DEVICE=(
        -device ide-cd,drive=cd0,bus=ide.1,bootindex=2
        -device ide-cd,drive=cd1,bus=ide.3
    )
    HD0_DEVICE=(-device ide-hd,drive=hd0,bus=ide.0,bootindex=1)
fi

qemu_pid=""

cleanup() {
    local _
    if [[ -n "$qemu_pid" ]] && kill -0 "$qemu_pid" 2>/dev/null; then
        kill -TERM "$qemu_pid" 2>/dev/null || true
        for _ in {1..50}; do
            kill -0 "$qemu_pid" 2>/dev/null || break
            sleep 0.1
        done
        if kill -0 "$qemu_pid" 2>/dev/null; then
            echo "QEMU не завершился по SIGTERM; отправляю SIGKILL" >&2
            kill -KILL "$qemu_pid" 2>/dev/null || true
        fi
        wait "$qemu_pid" 2>/dev/null || true
    fi
    qemu_pid=""
}

trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

# На время запуска игнорируем сигналы: между порождением фонового процесса и
# присваиванием qemu_pid ещё нечего завершать, а обработчик cleanup не должен
# выйти, оставив только что запущенный QEMU без присмотра.
trap '' INT TERM HUP
set +e
# Фоновый процесс сбрасывает унаследованное игнорирование сигналов, чтобы
# QEMU и его обёртки корректно завершались по SIGTERM/INT/HUP.
env --default-signal=INT,TERM,HUP "$DISKCTL" run "$QEMU" \
    -name "Ichlasstadt,debug-threads=on" \
    -uuid 8f3c2a1b-7d4e-4f6a-9b0c-1d2e3f4a5b6c \
    -machine q35,accel=kvm,usb=off \
    -nodefaults \
    -no-user-config \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$OVMF_VARS",cache=writethrough \
    -cpu "$CPU_ARCH,check=off,vendor=GenuineIntel,model-id=$CPU_MODEL @ $FREQ,hv-relaxed,hv-vapic,hv-time,hv-spinlocks=0x1fff" \
    -smp "$VM_VCPUS,sockets=1,cores=$VM_CORES,threads=$VM_THREADS" \
    -m "$VM_RAM_MB" \
    -mem-prealloc \
    -rtc base=localtime,driftfix=slew \
    -global ICH9-LPC.disable_s3=1 \
    -global ICH9-LPC.disable_s4=1 \
    -device VGA,vgamem_mb=$VGAMEM_MB,edid=on,xres=$VGA_XRES,yres=$VGA_YRES,xmax=$VGA_XRES,ymax=$VGA_YRES,bus=pcie.0,addr=2 \
    -device ich9-usb-uhci1,id=usb,bus=pcie.0,addr=1d.0 \
    -device usb-tablet,bus=usb.0 \
    -audiodev pipewire,id=snd0 \
    -device ich9-intel-hda,id=hda,bus=pcie.0,addr=1b.0 \
    -device hda-duplex,bus=hda.0,audiodev=snd0 \
    -drive id=hd0,file="$IMG",format=raw,if=none,cache=none,aio=native,discard=ignore,rerror=stop,werror=stop \
    "${CD_DRIVE[@]}" \
    -drive id=hd1,file="$EXT",format=raw,if=none,cache=none,aio=native,discard=ignore,rerror=stop,werror=stop \
    "${HD0_DEVICE[@]}" \
    "${HD1_DEVICE[@]}" \
    "${CD_DEVICE[@]}" \
    -display "sdl,full-screen=$SDL_FULLSCREEN" &
qemu_pid=$!
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

"$PIN_VCPU" "$qemu_pid" "$VM_VCPUS" "$VM_PIN_CPUS" 7>&- 8>&- 9>&- || true

wait "$qemu_pid"
rc=$?
qemu_pid=""
set -e

if [[ "$rc" == 0 ]]; then
    "$OVMF" save || true
fi
exit "$rc"

# 2027-01-02T17:17:23
# sha256: dd56578f38c94d64db38bfcec0383688fd27700b07bd7e47ccbd077240eb4604
