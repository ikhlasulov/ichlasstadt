#!/usr/bin/env bash
set -euo pipefail

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")" && pwd -P) || exit 1

QEMU="$ROOT/qemu/init.sh"
QEMU_SHA256=e5cdf0c7a8da2fe89052f04d529b2ddbf8b38c69aed7c037852bd3bc51671ef9
DISKCTL="$ROOT/diskctl.sh"
DISKCTL_SHA256=42259602affdf1a46d958fae2c0d22e72db0bff41697849b97ace6d2b49114e9
ISO="$ROOT/install.iso"
ISO_SHA256=f4314e8547db7e9f8914fa57af74e145714e828c41cd6ab7b59cce5943e5089d
IMG="$ROOT/volumes/internal.raw"
EXT="$ROOT/volumes/external.raw"
OVMF_CODE="$ROOT/uefi/OVMF_CODE.fd"
OVMF_CODE_SHA256=6dcda1b2096375384c436de6335d6091097221e2661adfe78cb666ddfb865fd5
OVMF_VARS_ORIG="$ROOT/uefi/OVMF_VARS.orig.fd"
OVMF_VARS_ORIG_SHA256=6ed987af3a3c155be71665f510eae3e007eda9b8b94afd59d45e91c4a11565cc
OVMF_VARS="$ROOT/uefi/OVMF_VARS.fd"

INSTALL=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        -i|--install) INSTALL=1 ;;
        *) echo "Usage: $SELF [-i|--install]" >&2; exit 1 ;;
    esac
    shift
done

verify_sha256() {
    local file=$1 expected=$2 actual
    actual=$(sha256sum -- "$file" | awk '{print $1}')
    [[ "$actual" == "$expected" ]] || {
        echo "SHA-256 mismatch for $file: got $actual, expected $expected" >&2
        exit 1
    }
}

INIT_SHA256=$(tail -n 1 -- "$SELF" | awk '{print $3}')
INIT_ACTUAL_SHA256=$(head -n -1 -- "$SELF" | sha256sum | awk '{print $1}')
[[ "$INIT_SHA256" == "$INIT_ACTUAL_SHA256" ]] || {
    echo "SHA-256 mismatch for $SELF: got $INIT_ACTUAL_SHA256, expected $INIT_SHA256" >&2
    exit 1
}

[[ -f "$QEMU" && -x "$QEMU" && -r "$QEMU" && -s "$QEMU" ]] || {
    echo "Not an executable file: $QEMU" >&2
    exit 1
}
[[ -f "$DISKCTL" && -x "$DISKCTL" && -r "$DISKCTL" && -s "$DISKCTL" ]] || {
    echo "Not an executable file: $DISKCTL" >&2
    exit 1
}
for f in "$IMG" "$EXT"; do
    [[ -f "$f" && -r "$f" && -w "$f" && -s "$f" ]] || {
        echo "Missing, unreadable, read-only or empty disk image: $f" >&2
        exit 1
    }
done
[[ -f "$OVMF_CODE" && -r "$OVMF_CODE" && -s "$OVMF_CODE" ]] || {
    echo "Missing, unreadable or empty UEFI code: $OVMF_CODE" >&2
    exit 1
}
[[ -f "$OVMF_VARS_ORIG" && -r "$OVMF_VARS_ORIG" && -s "$OVMF_VARS_ORIG" ]] || {
    echo "Missing, unreadable or empty UEFI vars original: $OVMF_VARS_ORIG" >&2
    exit 1
}
verify_sha256 "$QEMU" "$QEMU_SHA256"
verify_sha256 "$DISKCTL" "$DISKCTL_SHA256"
verify_sha256 "$OVMF_CODE" "$OVMF_CODE_SHA256"
verify_sha256 "$OVMF_VARS_ORIG" "$OVMF_VARS_ORIG_SHA256"
if [[ "$INSTALL" == 1 ]]; then
    [[ -f "$ISO" && -r "$ISO" && -s "$ISO" ]] || {
        echo "Missing, unreadable or empty ISO: $ISO" >&2
        exit 1
    }
    verify_sha256 "$ISO" "$ISO_SHA256"
fi
if [[ ! -f "$OVMF_VARS" ]]; then
    cp -- "$OVMF_VARS_ORIG" "$OVMF_VARS"
fi
[[ -f "$OVMF_VARS" && -r "$OVMF_VARS" && -w "$OVMF_VARS" && -s "$OVMF_VARS" ]] || {
    echo "Missing, unreadable, read-only or empty UEFI vars: $OVMF_VARS" >&2
    exit 1
}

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

CD_DRIVE=()
CD_DEVICE=()
if [[ "$INSTALL" == 1 ]]; then
    CD_DRIVE=(-drive id=cd0,file="$ISO",format=raw,if=none,media=cdrom,readonly=on)
    CD_DEVICE=(-device ide-cd,drive=cd0,bus=ide.1,bootindex=2)
fi

exec "$DISKCTL" vm "$QEMU" \
    -name "Ichlasstadt" \
    -uuid 8f3c2a1b-7d4e-4f6a-9b0c-1d2e3f4a5b6c \
    -machine q35,accel=kvm,usb=off \
    -nodefaults \
    -no-user-config \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$OVMF_VARS" \
    -cpu "Skylake-Client-v4,check=off,vendor=GenuineIntel,model-id=Intel(R) Core(TM) i7-6700K CPU @ $FREQ,hv-relaxed,hv-vapic,hv-time,hv-spinlocks=0x1fff" \
    -smp 8,sockets=1,cores=4,threads=2 \
    -m 4096 \
    -rtc base=localtime,driftfix=slew \
    -global ICH9-LPC.disable_s3=1 \
    -global ICH9-LPC.disable_s4=1 \
    -device vmware-svga,vgamem_mb=64,bus=pcie.0,addr=2 \
    -device ich9-usb-uhci1,id=usb,bus=pcie.0,addr=1d.0 \
    -device usb-tablet,bus=usb.0 \
    -audiodev "$AUDIO",id=snd0 \
    -device ich9-intel-hda,id=hda,bus=pcie.0,addr=1b.0 \
    -device hda-duplex,bus=hda.0,audiodev=snd0 \
    -drive id=hd0,file="$IMG",format=raw,if=none \
    "${CD_DRIVE[@]}" \
    -drive id=hd1,file="$EXT",format=raw,if=none \
    -device ide-hd,drive=hd0,bus=ide.0,bootindex=1 \
    "${CD_DEVICE[@]}" \
    -device ide-hd,drive=hd1,bus=ide.2 \
    -nic none \
    -serial none \
    -parallel none \
    -monitor none \
    -display sdl,full-screen=on

# 2026-12-23T03:13:26
# sha256: 94515dbfca0a4701db542feef2244ffbeeaa7a9fd6d7b3ea6bc91a299061a960
