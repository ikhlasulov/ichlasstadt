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
ROOT=$(cd -- "$(dirname -- "$SELF")/../.." && pwd -P) || exit 1
source "$ROOT/libexec/ichlasstadt/common.sh"

usage() {
    echo "Использование: init.sh <программа|игра> [АРГУМЕНТЫ...]" >&2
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

APP_DIR="$ROOT/usr/local/$CATEGORY/$ID"
CONF="$APP_DIR/app.conf"
STATE="$ROOT/var/opt/native/$ID"
LOG="$STATE/$ID.log"

[[ -d "$APP_DIR" ]] || die "Не найдена установка: usr/local/$CATEGORY/$ID"
[[ -f "$CONF" && -r "$CONF" ]] ||
    die "Не найден файл описания: usr/local/$CATEGORY/$ID/app.conf"
need bwrap

APP_NAME=""
APP_EXEC=""
while IFS='=' read -r key value || [[ -n "$key" ]]; do
    value=${value%$'\r'}
    case "$key" in
        name) APP_NAME=$value ;;
        exec) APP_EXEC=$value ;;
    esac
done < "$CONF"

[[ -n "$APP_EXEC" ]] ||
    die "В usr/local/$CATEGORY/$ID/app.conf не указан параметр exec"
case "$APP_EXEC" in
    /*|..|../*|*/..|*/../*) die "Недопустимый путь exec в usr/local/$CATEGORY/$ID/app.conf" ;;
esac
TARGET="$APP_DIR/$APP_EXEC"
[[ -x "$TARGET" ]] ||
    die "Не найден исполняемый файл: usr/local/$CATEGORY/$ID/$APP_EXEC"

# Все изменяемые данные нативной программы или игры хранятся в видимом
# каталоге var/opt/native/<имя> — общем для программ и игр.
mkdir -p \
    "$STATE/home" \
    "$STATE/config" \
    "$STATE/data" \
    "$STATE/cache" \
    "$STATE/state" \
    "$STATE/tmp" \
    "$STATE/runtime"
chmod 700 "$STATE/runtime"

HOST_RUNTIME="${XDG_RUNTIME_DIR:-}"

# Wayland, D-Bus и PipeWire/PulseAudio используют сокеты в каталоге runtime
# хоста. Внутри песочницы /run доступен только для чтения, поэтому
# XDG_RUNTIME_DIR перенаправляется в var/, а сокеты хоста передаются
# абсолютными путями.
if [[ -n "${WAYLAND_DISPLAY:-}" && "$WAYLAND_DISPLAY" != /* && -n "$HOST_RUNTIME" ]]; then
    export WAYLAND_DISPLAY="$HOST_RUNTIME/$WAYLAND_DISPLAY"
fi
if [[ -n "$HOST_RUNTIME" ]]; then
    if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "$HOST_RUNTIME/bus" ]]; then
        export DBUS_SESSION_BUS_ADDRESS="unix:path=$HOST_RUNTIME/bus"
    fi
    if [[ -z "${PULSE_SERVER:-}" && -S "$HOST_RUNTIME/pulse/native" ]]; then
        export PULSE_SERVER="unix:$HOST_RUNTIME/pulse/native"
    fi
    if [[ -z "${PIPEWIRE_RUNTIME_DIR:-}" ]]; then
        export PIPEWIRE_RUNTIME_DIR="$HOST_RUNTIME"
    fi
fi

# Если рядом с приложением лежит правило KWin, применяем его к хосту до
# запуска песочницы: внутри bwrap домашний каталог хоста недоступен.
if [[ -f "$APP_DIR/kwin-rule.conf" ]]; then
    if ! "$ROOT/libexec/ichlasstadt/kwin-rule.sh" --apply "$APP_DIR/kwin-rule.conf"; then
        echo "${0##*/}: не удалось применить правило KWin для $ID" >&2
    fi
fi

export HOME="$STATE/home"
export XDG_CONFIG_HOME="$STATE/config"
export XDG_DATA_HOME="$STATE/data"
export XDG_CACHE_HOME="$STATE/cache"
export XDG_STATE_HOME="$STATE/state"
export XDG_RUNTIME_DIR="$STATE/runtime"
export TMPDIR="$STATE/tmp"
export TMP="$STATE/tmp"
export TEMP="$STATE/tmp"

# Интерфейс нативных программ и игр приводится к русской локали независимо
# от локали хоста, как и у встроенных приложений Ichlasstadt.
export LANG="ru_RU.UTF-8"
export LC_ALL="ru_RU.UTF-8"
export LANGUAGE="ru"

# Корень файловой системы доступен только для чтения; записывать можно
# лишь внутрь корня Ichlasstadt. /tmp подменяется приватной tmpfs, поэтому
# приложение не создаёт файлов в /tmp хоста и не оставляет скрытых каталогов
# вне var/opt/native. Сокет X11 пробрасывается только для подключения к XWayland.
# Приложение запускается отсоединённым от терминала (setsid), поэтому обёртка
# сразу возвращает управление, а терминал остаётся свободным. Весь его вывод
# записывается в видимый журнал var/opt/native/<имя>/<имя>.log.
setsid bwrap \
    --ro-bind / / \
    --dev /dev \
    --tmpfs /dev/shm \
    --dev-bind-try /dev/dri /dev/dri \
    --proc /proc \
    --tmpfs /tmp \
    --ro-bind-try /tmp/.X11-unix /tmp/.X11-unix \
    --bind "$ROOT" "$ROOT" \
    --chdir "$ROOT" \
    "$TARGET" "$@" \
    </dev/null >"$LOG" 2>&1 &

exit 0

# 2027-01-02T08:04:01
# sha256: 7aa7a3c30ee49c57819019b0aea6155033ddfc31a04f9069576be03c1918326d
