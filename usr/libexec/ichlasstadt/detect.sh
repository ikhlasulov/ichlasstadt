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
require_cmds awk kscreen-doctor jq sort
SYS=/sys/devices/system/cpu
DB="$ROOT/usr/share/ichlasstadt/cpu-models.tsv"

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
[[ -n "$ALLOWED_RAW" ]] || die "Не удалось определить доступные CPU хоста"
mapfile -t ALLOWED_LIST < <(expand_cpu_list "$ALLOWED_RAW" | sort -un)
(( ${#ALLOWED_LIST[@]} > 0 )) || die "Не удалось определить доступные CPU хоста"
[[ -r "$SYS/online" ]] || die "Не удалось прочитать список онлайн-CPU: $SYS/online"
declare -A ONLINE=()
while read -r cpu; do
    ONLINE["$cpu"]=1
done < <(expand_cpu_list "$(<"$SYS/online")")

detect_cpu() {
    [[ -r "$DB" ]] || die "База моделей CPU не найдена: $DB"

    local cpu sibling_file group core_groups host_cores
    local max_siblings cap_two cores threads model freq extra
    local group_cpus count idx c t tpc preferred_tpc best_idx best_cores best_pref
    local available budget_cores pref selected_idx guest_cores guest_threads
    local start pick thread pins pins_csv
    local -a db_cores=() db_threads=() db_model=() db_freq=() db_arch=()
    local -a eligible=()

    # Группируем разрешённые онлайн логические CPU по физическим ядрам.
    # Канонический ключ — отсортированный список доступных соседей, поэтому
    # ограниченный набор CPU или отключённый сосед не приведёт к расхождению
    # топологии гостя с реальной картой привязки. Все списки соседей
    # разбираются одним awk, без отдельного awk/sort на каждый CPU.
    local online_raw topo_input
    topo_input=""
    for cpu in "${ALLOWED_LIST[@]}"; do
        [[ -n "${ONLINE[$cpu]:-}" ]] || continue
        sibling_file="$SYS/cpu$cpu/topology/thread_siblings_list"
        [[ -r "$sibling_file" ]] || die "Не удалось прочитать топологию CPU $cpu: $sibling_file"
        topo_input+="$cpu"$'\t'"$(<"$sibling_file")"$'\n'
    done
    online_raw=$(<"$SYS/online")
    core_groups=()
    mapfile -t core_groups < <(
        printf '%s' "$topo_input" | awk -F'\t' \
            -v allowed_list="$ALLOWED_RAW" -v online_list="$online_raw" '
            function expand(list, out,   n, i, p, parts, range, cpu, count) {
                count = 0
                n = split(list, parts, ",")
                for (i = 1; i <= n; i++) {
                    p = parts[i]
                    if (p ~ /^[0-9]+-[0-9]+$/) {
                        split(p, range, "-")
                        for (cpu = range[1] + 0; cpu <= range[2] + 0; cpu++) out[++count] = cpu
                    } else if (p ~ /^[0-9]+$/) {
                        out[++count] = p + 0
                    }
                }
                return count
            }
            BEGIN {
                n = expand(allowed_list, tmp)
                for (i = 1; i <= n; i++) allowed[tmp[i]] = 1
                n = expand(online_list, tmp)
                for (i = 1; i <= n; i++) online[tmp[i]] = 1
            }
            {
                cpu = $1 + 0
                n = expand($2, tmp)
                m = 0
                for (i = 1; i <= n; i++) {
                    v = tmp[i]
                    if ((v in allowed) && (v in online)) vals[++m] = v
                }
                if (m == 0) vals[++m] = cpu
                for (i = 2; i <= m; i++) {
                    v = vals[i]
                    for (j = i - 1; j >= 1 && vals[j] > v; j--) vals[j + 1] = vals[j]
                    vals[j + 1] = v
                }
                key = ""
                prev = -1
                for (i = 1; i <= m; i++) {
                    v = vals[i]
                    if (v == prev) continue
                    prev = v
                    key = (key == "" ? v : key "," v)
                }
                if (!(key in seen)) {
                    seen[key] = 1
                    print key
                }
            }
        '
    )

    host_cores=${#core_groups[@]}
    (( host_cores > 0 )) || die "Не удалось определить топологию CPU хоста"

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
        [[ "${cores:-}" =~ ^[0-9]+$ && "${threads:-}" =~ ^[0-9]+$ &&
           -n "${model:-}" && -n "${freq:-}" && -n "${arch:-}" && -z "${extra:-}" ]] ||
            die "Некорректная строка базы моделей CPU в $DB"
        db_cores+=("$cores")
        db_threads+=("$threads")
        db_model+=("$model")
        db_freq+=("$freq")
        db_arch+=("$arch")
    done < "$DB"
    (( ${#db_cores[@]} > 0 )) || die "База моделей CPU пуста: $DB"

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

    (( best_idx >= 0 )) || die "Не найден подходящий профиль CPU для хоста в $DB"
    selected_idx=$best_idx
    guest_cores=${db_cores[$selected_idx]}
    guest_threads=$(( db_threads[$selected_idx] / db_cores[$selected_idx] ))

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
    local fallback="$1" cpu freq_file value max_freq=0
    # Берём максимальную положительную частоту среди доступных online-CPU,
    # чтобы результат не зависел от порядка CPU на гетерогенном хосте.
    for cpu in "${ALLOWED_LIST[@]}"; do
        [[ -n "${ONLINE[$cpu]:-}" ]] || continue
        freq_file="$SYS/cpu$cpu/cpufreq/cpuinfo_max_freq"
        [[ -r "$freq_file" ]] || continue
        value=$(<"$freq_file")
        [[ "$value" =~ ^[0-9]+$ ]] || continue
        if (( value > max_freq )); then
            max_freq=$value
        fi
    done
    if (( max_freq > 0 )); then
        awk -v f="$max_freq" 'BEGIN { printf "%.2fGHz\n", f / 1000000 }'
        return 0
    fi
    printf '%s\n' "$fallback"
}

# Qt-утилиты KDE требуют UTF-8 локаль, иначе предупреждают в терминале;
# для разбора и сортировки в остальной части скрипта сохраняется LC_ALL=C.
RES=$(LC_ALL=C.UTF-8 kscreen-doctor -j | jq -r '
    [.outputs[] | select(.enabled and .connected)] | sort_by(.priority) | .[0]
    | select(.) | . as $o
    | ($o.modes[] | select(.id == $o.currentModeId)) as $m
    | $o.rotation as $rot
    | $o.scale as $scale
    | select(($rot == 1 or $rot == 2 or $rot == 4 or $rot == 8)
             and (($scale | type) == "number") and $scale > 0)
    | (if ($rot == 2 or $rot == 8) then $m.size.height else $m.size.width end) as $w
    | (if ($rot == 2 or $rot == 8) then $m.size.width else $m.size.height end) as $h
    | "\(($w / $scale) | round) \(($h / $scale) | round)"') ||
    die "Не удалось получить данные kscreen-doctor"
[[ -n "$RES" ]] ||
    die "Не удалось определить разрешение экрана хоста (нет активного выхода)"
read -r XRES YRES <<< "$RES" || die "Не удалось определить разрешение экрана хоста"
[[ "${XRES:-}" =~ ^[0-9]+$ && "${YRES:-}" =~ ^[0-9]+$ ]] &&
    (( XRES > 0 && YRES > 0 )) || die "Не удалось определить разрешение экрана хоста"
CPU=$(detect_cpu)
IFS=$'\t' read -r VM_CORES VM_THREADS VM_PIN_CPUS CPU_MODEL CPU_FALLBACK_FREQ CPU_ARCH <<< "$CPU"
FREQ=$(detect_freq "$CPU_FALLBACK_FREQ")

printf '%s %s\n' "$XRES" "$YRES"
printf '%s\t%s\t%s\t%s\t%s\n' \
    "$VM_CORES" "$VM_THREADS" "$VM_PIN_CPUS" "$CPU_MODEL" "$CPU_ARCH"
printf '%s\n' "$FREQ"

# 2027-01-02T17:17:23
# sha256: e004f618b1c587f3463b1455c77a55d71c2b943f8a4b2a1eef8a94af4ef656a6
