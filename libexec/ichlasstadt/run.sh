#!/usr/bin/env bash
set -euo pipefail
[[ "${ICHLASSTADT_INTERNAL:-}" == 1 ]] || {
    echo "run.sh — внутренний скрипт; запускайте через bin/init.sh run" >&2
    exit 1
}

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
HERE=$(cd -- "$(dirname -- "$SELF")" && pwd -P) || exit 1
ROOT=$(cd -- "$HERE/../.." && pwd -P) || exit 1

REPAIR=0
for arg in "$@"; do
    case "$arg" in
        -r|--repair) REPAIR=1 ;;
        *)
            echo "Неизвестный аргумент: $arg" >&2
            echo "Использование: bin/init.sh run [-r|--repair]" >&2
            exit 2
            ;;
    esac
done

QEMU="$ROOT/bin/qemu.sh"
DISKCTL="$ROOT/bin/diskctl.sh"
KWIN_RULE="$ROOT/libexec/ichlasstadt/kwin-rule.sh"
ISO="$ROOT/share/ichlasstadt/images/install.iso"
VIRTIO_ISO="$ROOT/share/ichlasstadt/images/virtio.iso"
IMG="$ROOT/var/lib/ichlasstadt/internal.raw"
EXT="$ROOT/var/lib/ichlasstadt/external.raw"
OVMF_CODE="$ROOT/share/ichlasstadt/uefi/OVMF_CODE.fd"
OVMF_VARS_ORIG="$ROOT/share/ichlasstadt/uefi/OVMF_VARS.orig.fd"
OVMF_VARS="$ROOT/var/lib/ichlasstadt/OVMF_VARS.fd"
OVMF_VARS_GOLDEN="$ROOT/var/lib/ichlasstadt/OVMF_VARS.golden.fd"
export QEMU DISKCTL ISO VIRTIO_ISO IMG EXT OVMF_CODE OVMF_VARS_ORIG OVMF_VARS OVMF_VARS_GOLDEN REPAIR

"$ROOT/libexec/ichlasstadt/verify.sh"

# Стартуем с инициализированного хранилища переменных UEFI ограниченного
# размера. У сборки OVMF на 2 МБ маленький varstore: каждый раз использовать
# исходный шаблон медленно, потому что OVMF заново инициализирует значения по
# умолчанию, а накопление переменных запускает медленную сборку мусора раз в
# несколько загрузок. Снимок после первого успешного запуска даёт и то и
# другое: инициализированные переменные и отсутствие роста.
if [[ -s "$OVMF_VARS_GOLDEN" && "$(stat -c %s -- "$OVMF_VARS_GOLDEN")" == "$(stat -c %s -- "$OVMF_VARS_ORIG")" ]]; then
    cp -f -- "$OVMF_VARS_GOLDEN" "$OVMF_VARS"
else
    cp -f -- "$OVMF_VARS_ORIG" "$OVMF_VARS"
fi

HOST=$("$ROOT/libexec/ichlasstadt/detect.sh")
mapfile -t HOST_LINES <<< "$HOST"
read -r XRES YRES <<< "${HOST_LINES[0]}"
AUDIO=${HOST_LINES[1]}
IFS=$'\t' read -r VM_CORES VM_THREADS VM_PIN_CPUS CPU_MODEL CPU_FALLBACK_FREQ CPU_ARCH <<< "${HOST_LINES[2]}"
FREQ=${HOST_LINES[3]}
VM_VCPUS=$(( VM_CORES * VM_THREADS ))

# Если экран хоста больше 1280x800, запускаем окно с ограничением разрешения
# гостя до 1280x800. Иначе открываем полноэкранный режим в нативном разрешении.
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

if [[ "$SDL_FULLSCREEN" == off && -x "$KWIN_RULE" ]]; then
    "$KWIN_RULE" "$VGA_XRES" "$VGA_YRES" || true
fi

# Резервируем тройной буфер кадра 32 бита на пиксель под выбранное разрешение
# VGA и округляем вверх до степени двойки. Для 1280x800 это максимум 16 МБ.
VGAMEM_BYTES=$(( VGA_XRES * VGA_YRES * 4 * 3 ))
VGAMEM_MB=1
while (( VGAMEM_MB * 1048576 < VGAMEM_BYTES )); do
    VGAMEM_MB=$(( VGAMEM_MB * 2 ))
done

CD_DRIVE=()
CD_DEVICE=()
HD0_DEVICE=(-device virtio-blk-pci,drive=hd0,bus=pcie.0,addr=3,bootindex=1)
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
    if [[ -n "$qemu_pid" ]] && kill -0 "$qemu_pid" 2>/dev/null; then
        kill -TERM "$qemu_pid" 2>/dev/null || true
        wait "$qemu_pid" 2>/dev/null || true
    fi
    qemu_pid=""
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

set +e
"$DISKCTL" run "$QEMU" \
    -name "Ichlasstadt,debug-threads=on" \
    -uuid 8f3c2a1b-7d4e-4f6a-9b0c-1d2e3f4a5b6c \
    -machine q35,accel=kvm,usb=off \
    -nodefaults \
    -no-user-config \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$OVMF_VARS",cache=writethrough \
    -cpu "$CPU_ARCH,check=off,vendor=GenuineIntel,model-id=$CPU_MODEL @ $FREQ,hv-relaxed,hv-vapic,hv-time,hv-spinlocks=0x1fff" \
    -smp "$VM_VCPUS,sockets=1,cores=$VM_CORES,threads=$VM_THREADS" \
    -m 4096 \
    -rtc base=localtime,driftfix=slew \
    -global ICH9-LPC.disable_s3=1 \
    -global ICH9-LPC.disable_s4=1 \
    -device VGA,vgamem_mb=$VGAMEM_MB,edid=on,xres=$VGA_XRES,yres=$VGA_YRES,xmax=$VGA_XRES,ymax=$VGA_YRES,bus=pcie.0,addr=2 \
    -device ich9-usb-uhci1,id=usb,bus=pcie.0,addr=1d.0 \
    -device usb-mouse,bus=usb.0 \
    -audiodev "$AUDIO",id=snd0 \
    -device ich9-intel-hda,id=hda,bus=pcie.0,addr=1b.0 \
    -device hda-duplex,bus=hda.0,audiodev=snd0 \
    -drive id=hd0,file="$IMG",format=raw,if=none,cache=none,aio=native,discard=ignore,rerror=stop,werror=stop \
    "${CD_DRIVE[@]}" \
    -drive id=hd1,file="$EXT",format=raw,if=none,cache=none,aio=native,discard=ignore,rerror=stop,werror=stop \
    "${HD0_DEVICE[@]}" \
    -device virtio-blk-pci,drive=hd1,bus=pcie.0,addr=4 \
    "${CD_DEVICE[@]}" \
    -nic none \
    -serial none \
    -parallel none \
    -monitor none \
    -display "sdl,full-screen=$SDL_FULLSCREEN" &
qemu_pid=$!

if command -v taskset >/dev/null 2>&1; then
    IFS=, read -r -a pin_cpus <<< "$VM_PIN_CPUS"
    found=0
    for (( attempt = 0; attempt < 100; attempt++ )); do
        if ! kill -0 "$qemu_pid" 2>/dev/null; then
            break
        fi
        found=1
        for (( i = 0; i < VM_VCPUS; i++ )); do
            if ! grep -qxs "CPU $i/KVM" /proc/"$qemu_pid"/task/*/comm 2>/dev/null; then
                found=0
                break
            fi
        done
        if (( found )); then
            break
        fi
        sleep 0.1
    done

    if (( found )); then
        for (( i = 0; i < VM_VCPUS; i++ )); do
            tid=$(grep -lxs "CPU $i/KVM" /proc/"$qemu_pid"/task/*/comm 2>/dev/null | head -n1 | cut -d/ -f5)
            cpu=${pin_cpus[$i]:-}
            if [[ -n "$tid" && -n "$cpu" ]]; then
                taskset -pc "$cpu" "$tid" >/dev/null || \
                    echo "предупреждение: не удалось привязать CPU $i/KVM к CPU хоста $cpu" >&2
            else
                echo "предупреждение: не удалось найти/привязать CPU $i/KVM" >&2
            fi
        done
    elif kill -0 "$qemu_pid" 2>/dev/null; then
        echo "предупреждение: потоки vCPU QEMU не найдены; привязка vCPU пропущена" >&2
    fi
else
    echo "предупреждение: taskset не найден; привязка vCPU отключена" >&2
fi

wait "$qemu_pid"
rc=$?
qemu_pid=""
set -e

if [[ "$rc" == 0 && ! -s "$OVMF_VARS_GOLDEN" ]]; then
    tmp="$OVMF_VARS_GOLDEN.tmp"
    cp -f -- "$OVMF_VARS" "$tmp"
    mv -f -- "$tmp" "$OVMF_VARS_GOLDEN"
fi
exit "$rc"

# 2026-12-31T20:15:09
# sha256: fde570038f6859dcc989a31b2527531997c50a6c1d4fd5cd69cb670d01c9dac2
