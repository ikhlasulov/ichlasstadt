#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")" && pwd -P) || exit 1

QEMU="$ROOT/qemu/init.sh"
ISO="$ROOT/install.iso"
IMG="$ROOT/volumes/internal.raw"
EXT="$ROOT/volumes/external.raw"

[[ -f "$QEMU" && -x "$QEMU" ]] || { echo "Not an executable file: $QEMU" >&2; exit 1; }
[[ -f "$ISO" && -r "$ISO" && -s "$ISO" ]] || { echo "Missing, unreadable or empty ISO: $ISO" >&2; exit 1; }
for f in "$IMG" "$EXT"; do
    [[ -f "$f" && -r "$f" && -w "$f" && -s "$f" ]] || {
        echo "Missing, unreadable, read-only or empty disk image: $f" >&2
        exit 1
    }
done

R=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}

audio_alive() {
    case "$1" in
        pipewire)
            [[ -S "${PIPEWIRE_RUNTIME_DIR:-$R}/pipewire-0" ]] || return 1
            if command -v pw-cli >/dev/null 2>&1; then
                timeout 2 pw-cli info 0 >/dev/null 2>&1 || return 1
            fi
            ;;
        pa)
            [[ -n "${PULSE_SERVER:-}" || -S "$R/pulse/native" ]] || return 1
            if command -v pactl >/dev/null 2>&1; then
                timeout 2 pactl info >/dev/null 2>&1 || return 1
            fi
            ;;
        alsa)
            for dev in /dev/snd/pcmC*D*p; do
                if [[ -w "$dev" ]]; then
                    return 0
                fi
            done
            return 1
            ;;
        *)
            return 1
            ;;
    esac
}

AUDIO=none
for candidate in pipewire pa alsa; do
    if audio_alive "$candidate"; then
        AUDIO=$candidate
        break
    fi
done

FREQ_FILE=/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq
if [[ -r $FREQ_FILE ]]; then
    FREQ=$(awk '{ printf "%.2fGHz", $1 / 1000000 }' "$FREQ_FILE")
else
    FREQ=4.00GHz
fi

exec "$ROOT/diskctl.sh" vm "$QEMU" \
    -name "Ichlasstadt" \
    -uuid 8f3c2a1b-7d4e-4f6a-9b0c-1d2e3f4a5b6c \
    -machine pc,accel=kvm,usb=off \
    -nodefaults \
    -no-user-config \
    -cpu "Skylake-Client-v4,check=off,vendor=GenuineIntel,model-id=Intel(R) Core(TM) i7-6700K CPU @ $FREQ,hv-relaxed,hv-vapic,hv-time,hv-spinlocks=0x1fff" \
    -smp 8,sockets=1,cores=4,threads=2 \
    -m 4096 \
    -boot order=c \
    -rtc base=localtime,driftfix=slew \
    -vga vmware \
    -global vmware-svga.vgamem_mb=64 \
    -device piix3-usb-uhci \
    -device usb-tablet \
    -audiodev "$AUDIO",id=snd0 \
    -device intel-hda \
    -device hda-duplex,audiodev=snd0 \
    -drive file="$IMG",format=raw,if=ide,index=0,media=disk \
    -drive file="$ISO",format=raw,if=ide,index=1,media=cdrom,readonly=on \
    -drive file="$EXT",format=raw,if=ide,index=2,media=disk \
    -nic none \
    -serial none \
    -parallel none \
    -monitor none \
    -display sdl,full-screen=on

# 2026-12-15T03:11:50
# sha256: 5b314864e54c236e5c74877ec6728d122561fe94c7b876ecb256a5854d8de293
