#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

for c in readlink dirname mkdir chmod setsid cat; do
    command -v "$c" >/dev/null 2>&1 || {
        echo "${0##*/}: не найдена обязательная команда: $c" >&2
        exit 1
    }
done

SELF=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
ROOT=$(cd -- "$(dirname -- "$SELF")/../../.." && pwd -P) || exit 1
source "$ROOT/usr/libexec/ichlasstadt/common.sh"
source "$ROOT/usr/libexec/ichlasstadt/sandbox.sh"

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
prepare_sandbox_env "$STATE"
mkdir -p \
    "$PORTDATA/data/prefixes/DEFAULT" \
    "$PORTDATA/data/prefixes/DOTNET" \
    "$PORTDATA/data/dist" \
    "$PORTDATA/data/tmp"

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
export PORT_DATA_PATH="$PORTDATA"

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
launch_sandbox "$ROOT" "$STATE/portproton.log" "$BUNDLE/AppRun" "$@"

exit 0

# 2027-01-02T17:17:23
# sha256: 2118e877ee2c0288785f5acc26fbc9338535b5897023286b8b25266f06dfe1ad
