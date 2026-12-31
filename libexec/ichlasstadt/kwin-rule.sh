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
require_cmds kreadconfig6 kwriteconfig6 qdbus-qt6 mkdir rm

# Правило KWin для окна SDL: фиксирует переданный размер окна, чтобы оно не
# прыгало при смене видеорежима гостем. Вызывается из qemu.sh. В полноэкранном
# режиме (-r/--remove) правило удаляется, чтобы оно не применялось к окну.
usage() {
    echo "Использование: kwin-rule.sh ШИРИНА ВЫСОТА | kwin-rule.sh [-r|--remove]" >&2
    exit 2
}

MODE=set
WIDTH=
HEIGHT=
case "${1:-}" in
    -r|--remove)
        [[ $# -eq 1 ]] || usage
        MODE=remove
        ;;
    *)
        WIDTH=${1:-}
        HEIGHT=${2:-}
        [[ $# -eq 2 && "$WIDTH" =~ ^[0-9]+$ && "$HEIGHT" =~ ^[0-9]+$ ]] || usage
        ;;
esac
RULE=ichlasstadt-fixed-size
CFG="${XDG_CONFIG_HOME:-$HOME/.config}/kwinrulesrc"
PENDING="${XDG_RUNTIME_DIR:?}/ichlasstadt/kwin-rule.reload"

# Qt-утилиты KDE требуют UTF-8 локаль, иначе предупреждают в терминале.
read_cfg() {
    LC_ALL=C.UTF-8 kreadconfig6 --file "$CFG" --group "$1" --key "$2" 2>/dev/null
}

write_cfg() {
    LC_ALL=C.UTF-8 kwriteconfig6 --file "$CFG" --group "$1" --key "$2" "$3"
}

delete_cfg() {
    LC_ALL=C.UTF-8 kwriteconfig6 --file "$CFG" --group "$1" --key "$2" --delete
}

changed=0

rules=$(read_cfg General rules)
if [[ "$MODE" == set ]]; then
    case ",$rules," in
        *",$RULE,"*) ;;
        *)
            rules=${rules:+$rules,}$RULE
            write_cfg General rules "$rules"
            changed=1
            ;;
    esac
else
    new_rules=()
    if [[ -n "$rules" ]]; then
        IFS=, read -r -a old_rule_list <<< "$rules"
        for r in "${old_rule_list[@]}"; do
            [[ -n "$r" ]] || continue
            [[ "$r" == "$RULE" ]] && continue
            new_rules+=("$r")
        done
    fi
    new_rules_csv=$(IFS=,; printf '%s' "${new_rules[*]}")
    if [[ "$new_rules_csv" != "$rules" ]]; then
        write_cfg General rules "$new_rules_csv"
        rules=$new_rules_csv
        changed=1
    fi
fi

IFS=, read -r -a rule_list <<< "$rules"
count=${#rule_list[@]}
current_count=$(read_cfg General count)
if [[ "$current_count" != "$count" ]]; then
    write_cfg General count "$count"
    changed=1
fi

set_rule() {
    local current
    current=$(read_cfg "$RULE" "$1")
    if [[ "$current" != "$2" ]]; then
        write_cfg "$RULE" "$1" "$2"
        changed=1
    fi
}

RULE_KEYS=(Description minsize minsizerule maxsize maxsizerule wmclass wmclassmatch types)
if [[ "$MODE" == set ]]; then
    SIZE="$WIDTH,$HEIGHT"
    set_rule Description "Ichlasstadt — фиксированный размер окна ${WIDTH}x${HEIGHT}"
    set_rule minsize "$SIZE"
    set_rule minsizerule 2
    set_rule maxsize "$SIZE"
    set_rule maxsizerule 2
    set_rule wmclass "Ichlasstadt"
    set_rule wmclassmatch 1
    set_rule types 1
else
    for key in "${RULE_KEYS[@]}"; do
        if [[ -n "$(read_cfg "$RULE" "$key")" ]]; then
            delete_cfg "$RULE" "$key"
            changed=1
        fi
    done
fi

pending=0
[[ -e "$PENDING" ]] && pending=1
if (( changed || pending )); then
    if LC_ALL=C.UTF-8 qdbus-qt6 org.kde.KWin /KWin reconfigure >/dev/null 2>&1; then
        rm -f -- "$PENDING"
    else
        mkdir -p -- "${PENDING%/*}" 2>/dev/null || true
        : >"$PENDING" 2>/dev/null || true
        die "не удалось перечитать конфигурацию KWin"
    fi
fi

# 2027-01-01T06:24:16
# sha256: ed55970dafff4942cab3b8634847e20df6f63846c818eec509af6b8dce6d4d90
