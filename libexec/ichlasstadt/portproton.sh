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

BUNDLE="$ROOT/opt/portprotonqt"
STATE="$ROOT/var/opt/portprotonqt"
PORTDATA="$STATE/portdata"

[[ -x "$BUNDLE/AppRun" ]] ||
    die "Встроенный PortProtonQt не найден или не является исполняемым: $BUNDLE/AppRun"
need bwrap

# Все изменяемые данные PortProtonQt хранятся в видимом каталоге var/.
# Скрытые каталоги в HOME не используются: XDG-переменные указывают на
# отдельные видимые подкаталоги, а жёстко заданные пути в бандле заменены
# на XDG-эквиваленты.
mkdir -p \
    "$STATE/home" \
    "$STATE/config" \
    "$STATE/data" \
    "$STATE/cache" \
    "$STATE/state" \
    "$STATE/tmp" \
    "$STATE/runtime" \
    "$PORTDATA/data/prefixes/DEFAULT" \
    "$PORTDATA/data/prefixes/DOTNET" \
    "$PORTDATA/data/dist" \
    "$PORTDATA/data/tmp"
chmod 700 "$STATE/runtime"

if [[ ! -e "$STATE/config/PortProtonQt.conf" ]]; then
    cat > "$STATE/config/PortProtonQt.conf" <<EOF
[PortProton]
portdata_path = $PORTDATA

[Application]
version = 1.5.0
EOF
fi
if [[ ! -e "$STATE/config/PortProton.conf" ]]; then
    printf '%s\n' "$PORTDATA" > "$STATE/config/PortProton.conf"
fi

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

export HOME="$STATE/home"
export XDG_CONFIG_HOME="$STATE/config"
export XDG_DATA_HOME="$STATE/data"
export XDG_CACHE_HOME="$STATE/cache"
export XDG_STATE_HOME="$STATE/state"
export XDG_RUNTIME_DIR="$STATE/runtime"
export TMPDIR="$STATE/tmp"
export TMP="$STATE/tmp"
export TEMP="$STATE/tmp"
export PORT_DATA_PATH="$PORTDATA"

# Интерфейс и служебные скрипты PortProtonQt всегда работают с русской
# локалью независимо от локали хоста. LC_ALL переопределяет служебное
# LC_ALL=C, заданное выше для детерминированной работы самой обёртки.
export LANG="ru_RU.UTF-8"
export LC_ALL="ru_RU.UTF-8"
export LANGUAGE="ru"

# Корень файловой системы доступен только для чтения; записывать можно
# лишь внутрь корня Ichlasstadt. /tmp подменяется приватной tmpfs, поэтому
# Wine и служебные скрипты не создают файлов в /tmp хоста и не оставляют
# скрытых каталогов в дереве проекта; сокет X11 пробрасывается только для
# подключения к XWayland.
# Приложение запускается отсоединённым от терминала: обёртка сразу
# возвращает управление, поэтому один терминал не блокируется работающим
# PortProtonQt и в нём можно запускать другие программы и игры. Вывод
# PortProtonQt не засоряет терминал: он записывается в видимый журнал
# var/opt/portprotonqt/portproton.log. Сообщения самой обёртки об ошибках
# до запуска остаются в stderr.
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
    "$BUNDLE/AppRun" "$@" \
    </dev/null >"$STATE/portproton.log" 2>&1 &

exit 0

# 2027-01-01T10:55:33
# sha256: 156edfac3407047923015622f16d2ae3b369ebba6717d49d50177a6349d116ab
