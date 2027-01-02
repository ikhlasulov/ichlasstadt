#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

for c in readlink dirname mkdir chmod setsid; do
    command -v "$c" >/dev/null 2>&1 || {
        echo "${0##*/}: не найдена обязательная команда: $c" >&2
        exit 1
    }
done

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/../../.." && pwd -P) || exit 1
source "$ROOT/usr/libexec/ichlasstadt/common.sh"
source "$ROOT/usr/libexec/ichlasstadt/sandbox.sh"

usage() {
    echo "Использование: init.sh ИМЯ [АРГУМЕНТЫ...]" >&2
    exit 2
}

[[ $# -ge 2 ]] || usage
CATEGORY=$1
ID=$2
shift 2

case "$CATEGORY" in
    software|games) ;;
    *) die "Неизвестный раздел установки: $CATEGORY" ;;
esac

[[ "$ID" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] ||
    die "Недопустимое имя программы или игры: $ID"
[[ "$ID" == "." || "$ID" == ".." ]] && die "Недопустимое имя программы или игры: $ID"

APP_DIR="$ROOT/opt/native/$CATEGORY/$ID"
CONF="$APP_DIR/app.conf"
STATE="$ROOT/var/opt/native/$CATEGORY/$ID"
LOG="$STATE/$ID.log"

[[ -d "$APP_DIR" ]] || die "Не найдена установка: opt/native/$CATEGORY/$ID"
[[ -f "$CONF" && -r "$CONF" ]] ||
    die "Не найден файл описания: opt/native/$CATEGORY/$ID/app.conf"
need bwrap

APP_EXEC=""
while IFS='=' read -r key value || [[ -n "$key" ]]; do
    value=${value%$'\r'}
    if [[ "$key" == exec ]]; then
        APP_EXEC=$value
    fi
done < "$CONF"

[[ -n "$APP_EXEC" ]] ||
    die "В opt/native/$CATEGORY/$ID/app.conf не указан параметр exec"
case "$APP_EXEC" in
    /*|..|../*|*/..|*/../*) die "Недопустимый путь exec в opt/native/$CATEGORY/$ID/app.conf" ;;
esac
TARGET="$APP_DIR/$APP_EXEC"
[[ -f "$TARGET" && -x "$TARGET" ]] ||
    die "Не найден исполняемый файл: opt/native/$CATEGORY/$ID/$APP_EXEC"

# Если рядом с приложением лежит правило KWin, применяем его к хосту до
# запуска песочницы: внутри bwrap домашний каталог хоста доступен только для
# чтения, поэтому kwin-rule.sh не сможет изменить kwinrulesrc.
if [[ -f "$APP_DIR/kwin-rule.conf" ]]; then
    if ! "$ROOT/usr/libexec/ichlasstadt/kwin-rule.sh" --apply "$APP_DIR/kwin-rule.conf"; then
        echo "${0##*/}: не удалось применить правило KWin для $ID" >&2
    fi
fi

# Все изменяемые данные нативной программы или игры хранятся в видимом
# каталоге var/opt/native/<раздел>/<имя>, соответствующем пути пакета в /opt.
prepare_sandbox_env "$STATE"

# Корень файловой системы доступен только для чтения; записывать можно
# лишь внутрь корня Ichlasstadt. /tmp подменяется приватной tmpfs, поэтому
# приложение не создаёт файлов в /tmp хоста и не оставляет скрытых каталогов
# вне var/opt/native. Сокет X11 пробрасывается только для подключения к XWayland.
# Приложение запускается отсоединённым от терминала (setsid), поэтому обёртка
# сразу возвращает управление, а терминал остаётся свободным. Весь его вывод
# записывается в видимый журнал var/opt/native/<раздел>/<имя>/<имя>.log.
launch_sandbox "$ROOT" "$LOG" "$TARGET" "$@"

exit 0

# 2027-01-02T17:17:23
# sha256: 8b54e5aa574ea2156bbbc43530f7a305bc3df4c29938620e8e26e5e6fb4a826f
