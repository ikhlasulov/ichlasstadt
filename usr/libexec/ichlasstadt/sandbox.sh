#!/usr/bin/env bash
# Общая подготовка изолированного окружения bwrap для native.sh и
# portproton.sh. Файл подключается через source после common.sh.

[[ "${ICHLASSTADT_INTERNAL:-}" == 1 ]] || {
    echo "${0##*/} — внутренний скрипт; запускайте через ./init.sh" >&2
    exit 1
}

# prepare_sandbox_env STATE_DIR
# Создаёт XDG-подкаталоги состояния, перенаправляет сокеты хоста на
# абсолютные пути и выставляет локаль и переменные окружения песочницы.
prepare_sandbox_env() {
    local state=$1 host_runtime
    mkdir -p \
        "$state/home" \
        "$state/config" \
        "$state/data" \
        "$state/cache" \
        "$state/state" \
        "$state/tmp" \
        "$state/runtime"
    chmod 700 "$state/runtime"

    host_runtime="${XDG_RUNTIME_DIR:-/run/user/$UID}"
    if [[ -n "${WAYLAND_DISPLAY:-}" && "$WAYLAND_DISPLAY" != /* ]]; then
        export WAYLAND_DISPLAY="$host_runtime/$WAYLAND_DISPLAY"
    fi
    if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "$host_runtime/bus" ]]; then
        export DBUS_SESSION_BUS_ADDRESS="unix:path=$host_runtime/bus"
    fi
    if [[ -z "${PULSE_SERVER:-}" && -S "$host_runtime/pulse/native" ]]; then
        export PULSE_SERVER="unix:$host_runtime/pulse/native"
    fi
    if [[ -z "${PIPEWIRE_RUNTIME_DIR:-}" ]]; then
        export PIPEWIRE_RUNTIME_DIR="$host_runtime"
    fi

    export HOME="$state/home"
    export XDG_CONFIG_HOME="$state/config"
    export XDG_DATA_HOME="$state/data"
    export XDG_CACHE_HOME="$state/cache"
    export XDG_STATE_HOME="$state/state"
    export XDG_RUNTIME_DIR="$state/runtime"
    export TMPDIR="$state/tmp"
    export TMP="$state/tmp"
    export TEMP="$state/tmp"

    export LANG="ru_RU.UTF-8"
    export LC_ALL="ru_RU.UTF-8"
    export LANGUAGE="ru"
}

# launch_sandbox ROOT LOG COMMAND [ARGUMENTS...]
# Запускает COMMAND в bwrap в фоне, отсоединённым от терминала, с выводом в LOG.
launch_sandbox() {
    local root=$1 log=$2
    shift 2
    setsid bwrap \
        --ro-bind / / \
        --dev /dev \
        --tmpfs /dev/shm \
        --dev-bind-try /dev/dri /dev/dri \
        --proc /proc \
        --tmpfs /tmp \
        --ro-bind-try /tmp/.X11-unix /tmp/.X11-unix \
        --bind "$root" "$root" \
        --chdir "$root" \
        "$@" \
        </dev/null >"$log" 2>&1 &
}

# 2027-01-02T17:17:23
# sha256: 271cb927994f153daf9cf4695adfc3459b1a256d93020f20ce11563cfb92821c
