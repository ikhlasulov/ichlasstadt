#!/usr/bin/env bash
set -euo pipefail
[[ "${ICHLASSTADT_INTERNAL:-}" == 1 ]] || {
    echo "detect.sh — внутренний скрипт; запускайте через bin/init.sh run" >&2
    exit 1
}

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
HERE=$(cd -- "$(dirname -- "$SELF")" && pwd -P) || exit 1
ROOT=$(cd -- "$HERE/../.." && pwd -P) || exit 1
SYS="${ICHLASSTADT_SYSFS_CPU:-/sys/devices/system/cpu}"
DB="$ROOT/share/ichlasstadt/cpu-models.tsv"

detect_resolution() {
    local out
    if command -v kscreen-doctor >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
        out=$(kscreen-doctor -j 2>/dev/null | jq -r '
            [.outputs[] | select(.enabled and .connected)] | sort_by(.priority) | .[0]
            | select(.) | . as $o
            | ($o.modes[] | select(.id == $o.currentModeId))
            | "\(.size.width) \(.size.height)"' 2>/dev/null || true)
        [[ -n $out ]] && { echo "$out"; return; }
    fi
    if [[ "${XDG_CURRENT_DESKTOP:-}" == *GNOME* ]] && command -v gdbus >/dev/null 2>&1; then
        out=$(gdbus call --session \
            --dest org.gnome.Mutter.DisplayConfig \
            --object-path /org/gnome/Mutter/DisplayConfig \
            --method org.gnome.Mutter.DisplayConfig.GetCurrentState 2>/dev/null | awk -v RS='\\(' '
                /is-current.: <true>/ {
                    split($0, a, ",")
                    print a[1] + 0, a[2] + 0
                    exit
                }' 2>/dev/null || true)
        [[ -n $out ]] && { echo "$out"; return; }
    fi
    if command -v wayland-info >/dev/null 2>&1; then
        out=$(wayland-info 2>/dev/null | awk '
            /width: [0-9]+ px, height: [0-9]+ px/ { w = $2; h = $5 }
            /flags:/ && /current/ { print w, h; exit }' 2>/dev/null || true)
        [[ -n $out ]] && { echo "$out"; return; }
    fi
    if command -v wlr-randr >/dev/null 2>&1; then
        out=$(wlr-randr 2>/dev/null | awk '
            /current/ && $1 ~ /^[0-9]+x[0-9]+$/ {
                sub("x", " ", $1); print $1; exit
            }' 2>/dev/null || true)
        [[ -n $out ]] && { echo "$out"; return; }
    fi
    if command -v xrandr >/dev/null 2>&1; then
        out=$(xrandr --current 2>/dev/null | awk '
            /^[^ \t].* connected/ { prim = / primary /; active = 1; next }
            /^[^ \t]/ { active = 0 }
            active && /\*/ && $1 ~ /^[0-9]+x[0-9]+$/ {
                s = $1; sub("x", " ", s)
                if (prim) { print s; found = 1; exit }
                if (!fallback) fallback = s
            }
            END { if (!found && fallback) print fallback }' 2>/dev/null || true)
        [[ -n $out ]] && { echo "$out"; return; }
    fi
    if command -v xdpyinfo >/dev/null 2>&1; then
        out=$(xdpyinfo 2>/dev/null | awk '
            /dimensions:/ { split($2, a, "x"); print a[1], a[2]; exit }' 2>/dev/null || true)
        [[ -n $out ]] && { echo "$out"; return; }
    fi
}

audio_alive() {
    local R=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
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

detect_audio() {
    local candidate
    for candidate in pipewire pa alsa; do
        if audio_alive "$candidate"; then
            echo "$candidate"
            return 0
        fi
    done
    echo none
}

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

detect_cpu() {
    [[ -r "$DB" ]] || {
        echo "База моделей CPU не найдена: $DB" >&2
        exit 1
    }

    local allowed_raw cpu sibling_file sibling_raw siblings group core_groups host_cores
    local max_siblings cap_two cores threads model freq extra
    local group_cpus count idx c t tpc preferred_tpc best_idx best_cores best_pref
    local available budget_cores pref selected_idx guest_cores guest_threads
    local eligible start pick thread pins pins_csv
    local -a allowed_list
    local -A allowed=()
    local -A online=()
    local -a db_cores=() db_threads=() db_model=() db_freq=() db_arch=()
    local -a eligible=()

    if [[ -n "${ICHLASSTADT_CPU_ALLOWED:-}" ]]; then
        allowed_raw=$ICHLASSTADT_CPU_ALLOWED
    else
        allowed_raw=$(awk '/^Cpus_allowed_list:/ { print $2; exit }' /proc/self/status)
    fi
    [[ -n "$allowed_raw" ]] || allowed_raw="0"
    mapfile -t allowed_list < <(expand_cpu_list "$allowed_raw" | sort -un)
    if (( ${#allowed_list[@]} == 0 )); then
        echo "Не удалось определить доступные CPU хоста" >&2
        exit 1
    fi
    for cpu in "${allowed_list[@]}"; do
        allowed["$cpu"]=1
    done

    local online_filter=0
    if [[ -r "$SYS/online" ]]; then
        online_filter=1
        while read -r cpu; do
            online["$cpu"]=1
        done < <(expand_cpu_list "$(<"$SYS/online")")
    fi

    # Группируем разрешённые онлайн логические CPU по физическим ядрам.
    # Канонический ключ — отсортированный список доступных соседей, поэтому
    # ограниченный набор CPU или отключённый сосед не приведёт к расхождению
    # топологии гостя с реальной картой привязки.
    local -A seen_group=()
    core_groups=()
    for cpu in "${allowed_list[@]}"; do
        if (( online_filter )) && [[ -z "${online[$cpu]:-}" ]]; then
            continue
        fi
        sibling_file="$SYS/cpu$cpu/topology/thread_siblings_list"
        if [[ -r "$sibling_file" ]]; then
            sibling_raw=$(<"$sibling_file")
        else
            sibling_raw="$cpu"
        fi
        siblings=()
        while read -r sibling; do
            [[ -n "$sibling" ]] || continue
            [[ -n "${allowed[$sibling]:-}" ]] || continue
            if (( online_filter )) && [[ -z "${online[$sibling]:-}" ]]; then
                continue
            fi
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
    local fallback=${1:-}
    local freq_file="${ICHLASSTADT_CPU_FREQ_FILE:-/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq}"
    if [[ -r $freq_file ]]; then
        awk '{ printf "%.2fGHz", $1 / 1000000 }' "$freq_file"
        echo
    elif [[ -n "$fallback" ]]; then
        printf '%s\n' "$fallback"
    else
        fallback=$(detect_cpu | cut -f5)
        printf '%s\n' "$fallback"
    fi
}

RES=$(detect_resolution)
read -r XRES YRES <<< "$RES"
[[ "${XRES:-}" =~ ^[0-9]+$ && "${YRES:-}" =~ ^[0-9]+$ ]] || {
    echo "Не удалось определить разрешение экрана хоста" >&2
    exit 1
}
AUDIO=$(detect_audio)
CPU=$(detect_cpu)
IFS=$'\t' read -r VM_CORES VM_THREADS VM_PIN_CPUS CPU_MODEL CPU_FALLBACK_FREQ CPU_ARCH <<< "$CPU"
FREQ=$(detect_freq "$CPU_FALLBACK_FREQ")

printf '%s %s\n' "$XRES" "$YRES"
printf '%s\n' "$AUDIO"
printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$VM_CORES" "$VM_THREADS" "$VM_PIN_CPUS" "$CPU_MODEL" "$CPU_FALLBACK_FREQ" "$CPU_ARCH"
printf '%s\n' "$FREQ"

# 2026-12-31T18:43:09
# sha256: 28c7890d6fae6c2c1a7009905463c51ea9ddf742a29360ff67bb8e9242b0a907
