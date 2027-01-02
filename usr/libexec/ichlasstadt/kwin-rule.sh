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
require_cmds kreadconfig6 kwriteconfig6 qdbus-qt6 mkdir rm

# Правило KWin для окна SDL: фиксирует переданный размер окна, чтобы оно не
# прыгало при смене видеорежима гостем. Вызывается из qemu.sh. В полноэкранном
# режиме (-r/--remove) правило удаляется, чтобы оно не применялось к окну.
# Режим --apply ФАЙЛ применяет правило из kwin-rule.conf пакета при запуске
# нативной программы или игры через native.sh.
usage() {
    echo "Использование: kwin-rule.sh ШИРИНА ВЫСОТА | kwin-rule.sh [-r|--remove] | kwin-rule.sh --apply ФАЙЛ" >&2
    exit 2
}

MODE=
CONF_FILE=
WIDTH=
HEIGHT=
case "${1:-}" in
    --apply)
        [[ $# -eq 2 && -f "${2:-}" && -r "${2:-}" ]] || usage
        MODE=apply
        CONF_FILE=$2
        ;;
    -r|--remove)
        [[ $# -eq 1 ]] || usage
        MODE=remove
        ;;
    *)
        WIDTH=${1:-}
        HEIGHT=${2:-}
        [[ $# -eq 2 && "$WIDTH" =~ ^[0-9]+$ && "$HEIGHT" =~ ^[0-9]+$ ]] || usage
        MODE=set
        ;;
esac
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

RULE=
rule_keys=()
rule_vals=()
if [[ "$MODE" == apply ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
        line=${line%$'\r'}
        [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]] && continue
        [[ "$line" == *=* ]] || die "некорректная строка в $CONF_FILE: $line"
        key=${line%%=*}
        value=${line#*=}
        [[ "$key" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]] ||
            die "некорректный ключ в $CONF_FILE: $key"
        [[ -n "$value" ]] || die "пустое значение ключа $key в $CONF_FILE"
        if [[ "$key" == rule ]]; then
            [[ "$value" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$value" != General ]] ||
                die "некорректное имя правила в $CONF_FILE: $value"
            [[ -z "$RULE" ]] || die "имя правила указано в $CONF_FILE несколько раз"
            RULE=$value
        else
            rule_keys+=("$key")
            rule_vals+=("$value")
        fi
    done < "$CONF_FILE"
    [[ -n "$RULE" ]] || die "в $CONF_FILE не указано имя правила (rule=...)"
    ((${#rule_keys[@]} > 0)) || die "в $CONF_FILE нет параметров правила"
else
    RULE=ichlasstadt-fixed-size
    if [[ "$MODE" == set ]]; then
        SIZE="$WIDTH,$HEIGHT"
        rule_keys=(Description minsize minsizerule maxsize maxsizerule wmclass wmclassmatch types)
        rule_vals=(
            "Ichlasstadt — фиксированный размер окна ${WIDTH}x${HEIGHT}"
            "$SIZE" 2
            "$SIZE" 2
            "Ichlasstadt" 1
            1
        )
    fi
fi

changed=0

rules=$(read_cfg General rules)
if [[ "$MODE" == remove ]]; then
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
else
    case ",$rules," in
        *",$RULE,"*) ;;
        *)
            rules=${rules:+$rules,}$RULE
            write_cfg General rules "$rules"
            changed=1
            ;;
    esac
fi

IFS=, read -r -a rule_list <<< "$rules"
count=${#rule_list[@]}
current_count=$(read_cfg General count)
if [[ "$current_count" != "$count" ]] &&
    [[ -n "$current_count" || "$count" != 0 || "$MODE" != remove ]]; then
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

if [[ "$MODE" == remove ]]; then
    RULE_KEYS=(Description minsize minsizerule maxsize maxsizerule wmclass wmclassmatch types)
    for key in "${RULE_KEYS[@]}"; do
        if [[ -n "$(read_cfg "$RULE" "$key")" ]]; then
            delete_cfg "$RULE" "$key"
            changed=1
        fi
    done
else
    for i in "${!rule_keys[@]}"; do
        set_rule "${rule_keys[$i]}" "${rule_vals[$i]}"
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

# 2027-01-02T17:17:23
# sha256: b68553015930337c217482602bbf9813488f38294f351ba5014af6ad0b4f5d2f
