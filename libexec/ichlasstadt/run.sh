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
ROOT=$(cd -- "$(dirname -- "$SELF")/../.." && pwd -P) || exit 1
source "$ROOT/libexec/ichlasstadt/common.sh"
require_cmds taskset flock mkdir sha256sum stat awk cp mv sleep rm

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

QEMU="$ROOT/libexec/ichlasstadt/qemu.sh"
DISKCTL="$ROOT/libexec/ichlasstadt/diskctl.sh"
KWIN_RULE="$ROOT/libexec/ichlasstadt/kwin-rule.sh"
ISO="$ROOT/share/ichlasstadt/images/install.iso"
VIRTIO_ISO="$ROOT/share/ichlasstadt/images/virtio.iso"
IMG="$ROOT/var/lib/ichlasstadt/internal.raw"
EXT="$ROOT/var/lib/ichlasstadt/external.raw"
OVMF_CODE="$ROOT/share/ichlasstadt/uefi/OVMF_CODE.fd"
OVMF_VARS_ORIG="$ROOT/share/ichlasstadt/uefi/OVMF_VARS.orig.fd"
OVMF_VARS="$ROOT/var/lib/ichlasstadt/OVMF_VARS.fd"
OVMF_VARS_GOLDEN="$ROOT/var/lib/ichlasstadt/OVMF_VARS.golden.fd"
OVMF_VARS_GOLDEN_META="$ROOT/var/lib/ichlasstadt/OVMF_VARS.golden.meta"
RUNTIME="${XDG_RUNTIME_DIR:?}/ichlasstadt"
export ISO VIRTIO_ISO IMG EXT OVMF_CODE OVMF_VARS_ORIG REPAIR

"$ROOT/libexec/ichlasstadt/verify.sh"

# Не даём двум одновременным запускам перезаписывать общий OVMF_VARS.fd и
# готовить снимок, пока работает предыдущая VM.
mkdir -p -- "$RUNTIME" || die "Не удалось создать каталог времени выполнения: $RUNTIME"
exec 7>"$RUNTIME/run.lock"
flock -n 7 || die "Виртуальная машина уже запущена"

# Стартуем с инициализированного хранилища переменных UEFI ограниченного
# размера. У сборки OVMF на 2 МБ маленький varstore: каждый раз использовать
# исходный шаблон медленно, потому что OVMF заново инициализирует значения по
# умолчанию, а накопление переменных запускает медленную сборку мусора раз в
# несколько загрузок. Снимок после первого успешного запуска даёт и то и
# другое: инициализированные переменные и отсутствие роста. Действительный
# снимок намеренно не обновляется последующими запусками (он фиксированный);
# новый снимок сохраняется только при его отсутствии или недействительности.
# Снимок действителен, только если совпадает с текущими OVMF_CODE и
# OVMF_VARS.orig (в том числе по SHA-256) и не был повреждён.
ovmf_code_sha=$(sha256sum -- "$OVMF_CODE" | awk '{print $1}')
ovmf_vars_sha=$(sha256sum -- "$OVMF_VARS_ORIG" | awk '{print $1}')
golden_ok=0
if [[ -s "$OVMF_VARS_GOLDEN" && -r "$OVMF_VARS_GOLDEN_META" &&
      "$(stat -c %s -- "$OVMF_VARS_GOLDEN")" == "$(stat -c %s -- "$OVMF_VARS_ORIG")" ]]; then
    meta_code=""
    meta_vars=""
    meta_golden=""
    if read -r meta_code meta_vars meta_golden < "$OVMF_VARS_GOLDEN_META" &&
       [[ "$meta_code" == "$ovmf_code_sha" && "$meta_vars" == "$ovmf_vars_sha" &&
          -n "$meta_golden" ]]; then
        golden_sha=$(sha256sum -- "$OVMF_VARS_GOLDEN" | awk '{print $1}')
        if [[ "$golden_sha" == "$meta_golden" ]]; then
            golden_ok=1
        fi
    fi
fi
if (( golden_ok )); then
    cp -f -- "$OVMF_VARS_GOLDEN" "$OVMF_VARS" ||
        die "Не удалось восстановить $OVMF_VARS из снимка"
else
    cp -f -- "$OVMF_VARS_ORIG" "$OVMF_VARS" ||
        die "Не удалось восстановить $OVMF_VARS из исходного шаблона"
fi

HOST=$("$ROOT/libexec/ichlasstadt/detect.sh")
mapfile -t HOST_LINES <<< "$HOST"
read -r XRES YRES <<< "${HOST_LINES[0]}"
IFS=$'\t' read -r VM_CORES VM_THREADS VM_PIN_CPUS CPU_MODEL CPU_ARCH <<< "${HOST_LINES[1]}"
FREQ=${HOST_LINES[2]}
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

if [[ "$SDL_FULLSCREEN" == off ]]; then
    kwin_rule_args=("$VGA_XRES" "$VGA_YRES")
else
    kwin_rule_args=(--remove)
fi
if ! "$KWIN_RULE" "${kwin_rule_args[@]}"; then
    echo "предупреждение: не удалось обновить правило KWin" >&2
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
    -audiodev pipewire,id=snd0 \
    -device ich9-intel-hda,id=hda,bus=pcie.0,addr=1b.0 \
    -device hda-duplex,bus=hda.0,audiodev=snd0 \
    -drive id=hd0,file="$IMG",format=raw,if=none,cache=none,aio=native,discard=ignore,rerror=stop,werror=stop \
    "${CD_DRIVE[@]}" \
    -drive id=hd1,file="$EXT",format=raw,if=none,cache=none,aio=native,discard=ignore,rerror=stop,werror=stop \
    "${HD0_DEVICE[@]}" \
    -device virtio-blk-pci,drive=hd1,bus=pcie.0,addr=4 \
    "${CD_DEVICE[@]}" \
    -display "sdl,full-screen=$SDL_FULLSCREEN" &
qemu_pid=$!
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

IFS=, read -r -a pin_cpus <<< "$VM_PIN_CPUS"
vcpu_tid=()
found=0
for (( attempt = 0; attempt < 300; attempt++ )); do
    if ! kill -0 "$qemu_pid" 2>/dev/null; then
        break
    fi
    for comm_file in /proc/"$qemu_pid"/task/*/comm; do
        [[ -r "$comm_file" ]] || continue
        IFS= read -r comm < "$comm_file" || continue
        if [[ "$comm" =~ ^CPU\ ([0-9]+)/ ]]; then
            idx=${BASH_REMATCH[1]}
            if [[ -z "${vcpu_tid[$idx]:-}" ]]; then
                tid=${comm_file%/comm}
                vcpu_tid[$idx]=${tid##*/}
            fi
        fi
    done
    found=1
    for (( i = 0; i < VM_VCPUS; i++ )); do
        if [[ -z "${vcpu_tid[$i]:-}" ]]; then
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
        tid=${vcpu_tid[$i]}
        cpu=${pin_cpus[$i]:-}
        if [[ -z "$cpu" ]]; then
            echo "предупреждение: не задан CPU хоста для vCPU $i" >&2
            continue
        fi
        if ! taskset -pc "$cpu" "$tid" >/dev/null; then
            echo "предупреждение: не удалось привязать vCPU $i (tid $tid) к CPU хоста $cpu" >&2
        fi
    done
elif kill -0 "$qemu_pid" 2>/dev/null; then
    echo "предупреждение: потоки vCPU QEMU не найдены за 30 с; привязка vCPU пропущена" >&2
fi

wait "$qemu_pid"
rc=$?
qemu_pid=""
set -e

if [[ "$rc" == 0 && "$golden_ok" != 1 ]]; then
    tmp="$OVMF_VARS_GOLDEN.tmp"
    tmp_meta="$OVMF_VARS_GOLDEN_META.tmp"
    if cp -f -- "$OVMF_VARS" "$tmp"; then
        new_golden_sha=$(sha256sum -- "$tmp" | awk '{print $1}')
        if ! { printf '%s %s %s\n' "$ovmf_code_sha" "$ovmf_vars_sha" "$new_golden_sha" >"$tmp_meta" &&
               mv -f -- "$tmp" "$OVMF_VARS_GOLDEN" &&
               mv -f -- "$tmp_meta" "$OVMF_VARS_GOLDEN_META"; }; then
            rm -f -- "$tmp" "$tmp_meta"
            echo "предупреждение: не удалось сохранить снимок OVMF_VARS" >&2
        fi
    else
        echo "предупреждение: не удалось сохранить снимок OVMF_VARS" >&2
    fi
fi
exit "$rc"

# 2027-01-01T05:49:53
# sha256: f5e2c28f463a1609809964f03734ca7490fac9e9d19b86fc144f94c74fe932c8
