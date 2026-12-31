#!/usr/bin/env bash
set -euo pipefail

# Правило KWin для окна SDL: фиксирует размер окна 1280x800, чтобы оно не
# прыгало при смене видеорежима гостем. Вызывается обёрткой qemu.sh.
[[ "${XDG_CURRENT_DESKTOP:-}" == *KDE* ]] || exit 0

RULE=ichlasstadt-fixed-size
CFG="${XDG_CONFIG_HOME:-$HOME/.config}/kwinrulesrc"

KWRITE=$(command -v kwriteconfig6 || command -v kwriteconfig5 || true)
KREAD=$(command -v kreadconfig6 || command -v kreadconfig5 || true)
[[ -n "$KWRITE" && -n "$KREAD" ]] || exit 0

read_cfg() {
    "$KREAD" --file "$CFG" --group "$1" --key "$2" 2>/dev/null || true
}

write_cfg() {
    "$KWRITE" --file "$CFG" --group "$1" --key "$2" "$3"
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
if [[ "$(read_cfg General count)" != "$count" ]]; then
    write_cfg General count "$count"
    changed=1
fi

set_rule() {
    if [[ "$(read_cfg "$RULE" "$1")" != "$2" ]]; then
        write_cfg "$RULE" "$1" "$2"
        changed=1
    fi
}

set_rule Description "Ichlasstadt — фиксированный размер окна 1280x800"
set_rule minsize "1280,800"
set_rule minsizerule 2
set_rule maxsize "1280,800"
set_rule maxsizerule 2
set_rule wmclass "Ichlasstadt"
set_rule wmclassmatch 1
set_rule types 1

if (( changed )); then
    if command -v qdbus-qt6 >/dev/null 2>&1; then
        qdbus-qt6 org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
    elif command -v qdbus >/dev/null 2>&1; then
        qdbus org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
    elif command -v dbus-send >/dev/null 2>&1; then
        dbus-send --session --dest=org.kde.KWin --type=method_call /KWin \
            org.kde.KWin.reconfigure >/dev/null 2>&1 || true
    fi
fi

# 2026-12-31T20:07:54
# sha256: 27f39d9726f9d75d8ee42f6f8d1168e7202aa421bac1a44ad1489ae5af6360d9
