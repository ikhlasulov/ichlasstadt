#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
[[ "${ICHLASSTADT_INTERNAL:-}" == 1 ]] || {
    echo "detect.sh — внутренний скрипт; запускайте через bin/init.sh run" >&2
    exit 1
}

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
HERE=$(cd -- "$(dirname -- "$SELF")" && pwd -P) || exit 1
ROOT=$(cd -- "$HERE/../.." && pwd -P) || exit 1
SYS=/sys/devices/system/cpu
DB="$ROOT/share/ichlasstadt/cpu-models.tsv"

for c in awk kscreen-doctor jq sort; do
    command -v "$c" >/dev/null 2>&1 || {
        echo "detect.sh: не найдена обязательная команда: $c" >&2
        exit 1
    }
done

expand_cpu_list() {
    awk -v list="$1" 'BEGIN {
        n = split(list, parts, ",")
        for (i = 1; i <= n; i++) {
            p = parts[i]
            if (p ~ /^[0-9]+-[0-9]+$/) {
                split(p, range, "-")
                for (cpu = range[1]; cpu <= range[2]; cpu++) print cpu
            } else if (p ~ /^[0-9]+$/) {
                print p
            }
        }
    }'
}

ALLOWED_RAW=$(awk '/^Cpus_allowed_list:/ { print $2; exit }' /proc/self/status)
[[ -n "$ALLOWED_RAW" ]] || {
    echo "Не удалось определить доступные CPU хоста" >&2
    exit 1
}
mapfile -t ALLOWED_LIST < <(expand_cpu_list "$ALLOWED_RAW" | sort -un)
(( ${#ALLOWED_LIST[@]} > 0 )) || {
    echo "Не удалось определить доступные CPU хоста" >&2
    exit 1
}
declare -A ALLOWED=()
for cpu in "${ALLOWED_LIST[@]}"; do
    ALLOWED["$cpu"]=1
done
[[ -r "$SYS/online" ]] || {
    echo "Не удалось прочитать список онлайн-CPU: $SYS/online" >&2
    exit 1
}
declare -A ONLINE=()
while read -r cpu; do
    ONLINE["$cpu"]=1
done < <(expand_cpu_list "$(<"$SYS/online")")

detect_cpu() {
    [[ -r "$DB" ]] || {
        echo "База моделей CPU не найдена: $DB" >&2
        exit 1
    }

    local cpu sibling_file sibling_raw siblings group core_groups host_cores
    local max_siblings cap_two cores threads model freq extra
    local group_cpus count idx c t tpc preferred_tpc best_idx best_cores best_pref
    local available budget_cores pref selected_idx guest_cores guest_threads
    local start pick thread pins pins_csv
    local -a db_cores=() db_threads=() db_model=() db_freq=() db_arch=()
    local -a eligible=()

    # Группируем разрешённые онлайн логические CPU по физическим ядрам.
    # Канонический ключ — отсортированный список доступных соседей, поэтому
    # ограниченный набор CPU или отключённый сосед не приведёт к расхождению
    # топологии гостя с реальной картой привязки.
    local -A seen_group=()
    core_groups=()
    for cpu in "${ALLOWED_LIST[@]}"; do
        [[ -n "${ONLINE[$cpu]:-}" ]] || continue
        sibling_file="$SYS/cpu$cpu/topology/thread_siblings_list"
        [[ -r "$sibling_file" ]] || {
            echo "Не удалось прочитать топологию CPU $cpu: $sibling_file" >&2
            exit 1
        }
        sibling_raw=$(<"$sibling_file")
        siblings=()
        while read -r sibling; do
            [[ -n "$sibling" ]] || continue
            [[ -n "${ALLOWED[$sibling]:-}" && -n "${ONLINE[$sibling]:-}" ]] || continue
            siblings+=("$sibling")
        done < <(expand_cpu_list "$sibling_raw" | sort -un)
        if (( ${#siblings[@]} == 0 )); then
            siblings=("$cpu")
        fi
        group=$(IFS=,; printf '%s' "${siblings[*]}")
        if [[ -z "${seen_group[$group]:-}" ]]; then
            seen_group["$group"]=1
            core_groups+=("$group")
        fi
    done

    host_cores=${#core_groups[@]}
    if (( host_cores == 0 )); then
        echo "Не удалось определить топологию CPU хоста" >&2
        exit 1
    fi

    max_siblings=1
    cap_two=0
    for group in "${core_groups[@]}"; do
        IFS=, read -r -a group_cpus <<< "$group"
        count=${#group_cpus[@]}
        if (( count > max_siblings )); then
            max_siblings=$count
        fi
        if (( count >= 2 )); then
            cap_two=$(( cap_two + 1 ))
        fi
    done

    while IFS=$'\t' read -r cores threads model freq arch extra; do
        [[ -n "${cores:-}" ]] || continue
        [[ "$cores" == \#* ]] && continue
        if [[ ! "${cores:-}" =~ ^[0-9]+$ || ! "${threads:-}" =~ ^[0-9]+$ || -z "${model:-}" || -z "${freq:-}" || -z "${arch:-}" || -n "${extra:-}" ]]; then
            echo "Некорректная строка базы моделей CPU в $DB" >&2
            exit 1
        fi
        db_cores+=("$cores")
        db_threads+=("$threads")
        db_model+=("$model")
        db_freq+=("$freq")
        db_arch+=("$arch")
    done < "$DB"
    if (( ${#db_cores[@]} == 0 )); then
        echo "База моделей CPU пуста: $DB" >&2
        exit 1
    fi

    # Хосту резервируется хотя бы одно физическое ядро (если ядер больше
    # одного), чтобы его потоки и потоки QEMU не оставались без CPU.
    budget_cores=$(( host_cores - 1 ))
    (( budget_cores < 1 )) && budget_cores=1

    # Выбираем самый крупный профиль из базы, который помещается в бюджет
    # физических ядер хоста и соответствует поддержке SMT. При равном числе
    # ядер предпочитаем профиль с тем же числом потоков на ядро, что у хоста.
    preferred_tpc=1
    if (( max_siblings >= 2 )); then
        preferred_tpc=2
    fi

    best_idx=-1
    best_cores=-1
    best_pref=-1
    for (( idx = 0; idx < ${#db_cores[@]}; idx++ )); do
        c=${db_cores[$idx]}
        t=${db_threads[$idx]}
        if (( c <= 0 || t <= 0 )); then
            continue
        fi
        if (( t % c != 0 )); then
            continue
        fi
        tpc=$(( t / c ))
        if (( tpc < 1 || tpc > 2 || tpc > max_siblings )); then
            continue
        fi
        if (( tpc == 2 )); then
            available=$cap_two
            (( available > budget_cores )) && available=$budget_cores
        else
            available=$budget_cores
        fi
        if (( c > available )); then
            continue
        fi

        pref=0
        if (( tpc == preferred_tpc )); then
            pref=1
        fi
        if (( c > best_cores || (c == best_cores && pref > best_pref) )); then
            best_idx=$idx
            best_cores=$c
            best_pref=$pref
        fi
    done

    if (( best_idx < 0 )); then
        echo "Не найден подходящий профиль CPU для хоста в $DB" >&2
        exit 1
    fi
    selected_idx=$best_idx
    guest_cores=${db_cores[$selected_idx]}
    guest_threads=$(( db_threads[$selected_idx] / db_cores[$selected_idx] ))

    eligible=()
    for group in "${core_groups[@]}"; do
        IFS=, read -r -a group_cpus <<< "$group"
        if (( ${#group_cpus[@]} >= guest_threads )); then
            eligible+=("$group")
        fi
    done
    if (( guest_cores > ${#eligible[@]} )); then
        guest_cores=${#eligible[@]}
    fi

    start=$(( ${#eligible[@]} - guest_cores ))
    pins=()
    for (( pick = start; pick < ${#eligible[@]}; pick++ )); do
        IFS=, read -r -a group_cpus <<< "${eligible[$pick]}"
        for (( thread = 0; thread < guest_threads; thread++ )); do
            pins+=("${group_cpus[$thread]}")
        done
    done
    pins_csv=$(IFS=,; printf '%s' "${pins[*]}")
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$guest_cores" "$guest_threads" "$pins_csv" \
        "${db_model[$selected_idx]}" "${db_freq[$selected_idx]}" "${db_arch[$selected_idx]}"
}

detect_freq() {
    local fallback="$1" cpu freq_file
    for cpu in "${ALLOWED_LIST[@]}"; do
        [[ -n "${ONLINE[$cpu]:-}" ]] || continue
        freq_file="$SYS/cpu$cpu/cpufreq/cpuinfo_max_freq"
        if [[ -r "$freq_file" ]]; then
            awk '{ printf "%.2fGHz\n", $1 / 1000000 }' "$freq_file"
            return 0
        fi
    done
    printf '%s\n' "$fallback"
}

RES=$(kscreen-doctor -j | jq -r '
    [.outputs[] | select(.enabled and .connected)] | sort_by(.priority) | .[0]
    | select(.) | . as $o
    | ($o.modes[] | select(.id == $o.currentModeId)) as $m
    | $o.rotation as $rot
    | $o.scale as $scale
    | select(($rot == 1 or $rot == 2 or $rot == 4 or $rot == 8)
             and (($scale | type) == "number") and $scale > 0)
    | (if ($rot == 2 or $rot == 8) then $m.size.height else $m.size.width end) as $w
    | (if ($rot == 2 or $rot == 8) then $m.size.width else $m.size.height end) as $h
    | "\(($w / $scale) | round) \(($h / $scale) | round)"') || {
    echo "Не удалось получить данные kscreen-doctor" >&2
    exit 1
}
read -r XRES YRES <<< "$RES"
[[ "${XRES:-}" =~ ^[0-9]+$ && "${YRES:-}" =~ ^[0-9]+$ ]] &&
    (( XRES > 0 && YRES > 0 )) || {
    echo "Не удалось определить разрешение экрана хоста" >&2
    exit 1
}
CPU=$(detect_cpu)
IFS=$'\t' read -r VM_CORES VM_THREADS VM_PIN_CPUS CPU_MODEL CPU_FALLBACK_FREQ CPU_ARCH <<< "$CPU"
FREQ=$(detect_freq "$CPU_FALLBACK_FREQ")

printf '%s %s\n' "$XRES" "$YRES"
printf '%s\t%s\t%s\t%s\t%s\n' \
    "$VM_CORES" "$VM_THREADS" "$VM_PIN_CPUS" "$CPU_MODEL" "$CPU_ARCH"
printf '%s\n' "$FREQ"

# 2027-01-01T04:59:33
# sha256: d4660c7f78b802c0b36488124c82092e8c894479cb112702014c3974c3c3e5b5
