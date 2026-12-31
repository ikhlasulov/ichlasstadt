#!/usr/bin/env bash
set -euo pipefail

# Правило KWin для окна SDL: фиксирует переданный размер окна, чтобы оно не
# прыгало при смене видеорежима гостем. Вызывается из run.sh.
WIDTH=${1:-}
HEIGHT=${2:-}
if [[ $# -ne 2 || ! "$WIDTH" =~ ^[0-9]+$ || ! "$HEIGHT" =~ ^[0-9]+$ ]]; then
    echo "Использование: kwin-rule.sh ШИРИНА ВЫСОТА" >&2
    exit 2
fi
for c in kreadconfig6 kwriteconfig6 qdbus-qt6; do
    command -v "$c" >/dev/null 2>&1 || {
        echo "kwin-rule.sh: не найдена обязательная команда: $c" >&2
        exit 1
    }
done
RULE=ichlasstadt-fixed-size
CFG="${XDG_CONFIG_HOME:-$HOME/.config}/kwinrulesrc"

read_cfg() {
    kreadconfig6 --file "$CFG" --group "$1" --key "$2" 2>/dev/null
}

write_cfg() {
    kwriteconfig6 --file "$CFG" --group "$1" --key "$2" "$3"
}

changed=0

rules=$(read_cfg General rules)
case ",$rules," in
    *",$RULE,"*) ;;
    *)
        rules=${rules:+$rules,}$RULE
        write_cfg General rules "$rules"
        changed=1
        ;;
esac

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

SIZE="$WIDTH,$HEIGHT"
set_rule Description "Ichlasstadt — фиксированный размер окна ${WIDTH}x${HEIGHT}"
set_rule minsize "$SIZE"
set_rule minsizerule 2
set_rule maxsize "$SIZE"
set_rule maxsizerule 2
set_rule wmclass "Ichlasstadt"
set_rule wmclassmatch 1
set_rule types 1

if (( changed )); then
    if ! qdbus-qt6 org.kde.KWin /KWin reconfigure >/dev/null 2>&1; then
        echo "kwin-rule.sh: не удалось перечитать конфигурацию KWin" >&2
        exit 1
    fi
fi

# 2027-01-01T04:59:33
# sha256: bfbf37ef348d2fd3be8a724060b3a7109303064ab8a7bc41aed2b632185c6090
