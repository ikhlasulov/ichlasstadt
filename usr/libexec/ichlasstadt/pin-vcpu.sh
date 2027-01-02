#!/usr/bin/env bash
# Привязка потоков vCPU запущенного QEMU к выделенным CPU хоста.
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
require_cmds sleep taskset

usage() {
    echo "Использование: pin-vcpu.sh PID ЧИСЛО_VCPU СПИСОК_CPU" >&2
    exit 2
}

[[ $# -eq 3 && "$1" =~ ^[1-9][0-9]*$ && "$2" =~ ^[1-9][0-9]*$ && -n "$3" ]] ||
    usage

pid=$1
vcpus=$2
pins_csv=$3
IFS=, read -r -a pin_cpus <<< "$pins_csv"

# Имена потоков QEMU задаются через debug-threads=on: CPU n/KVM.
vcpu_tid=()
found=0
for (( attempt = 0; attempt < 300; attempt++ )); do
    if ! kill -0 "$pid" 2>/dev/null; then
        break
    fi
    for comm_file in /proc/"$pid"/task/*/comm; do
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
    for (( i = 0; i < vcpus; i++ )); do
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
    for (( i = 0; i < vcpus; i++ )); do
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
elif kill -0 "$pid" 2>/dev/null; then
    echo "предупреждение: потоки vCPU QEMU не найдены за 30 с; привязка vCPU пропущена" >&2
fi

# 2027-01-02T17:17:23
# sha256: a7a842e0eed37011e1783fcebb19b74301c83cbaa385f0a9aac763b6ac5de9b5
