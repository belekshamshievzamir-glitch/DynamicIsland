#!/bin/zsh
# Собирает DynamicIsland.app и устанавливает в ~/Applications.
#   ./build.sh        — собрать и установить
#   ./build.sh --run  — собрать, установить и (пере)запустить
#
# Почему не на Рабочем столе: он синхронизируется с iCloud, а iCloud добавляет
# к папкам атрибуты (FinderInfo), из-за которых codesign отказывается подписывать.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

STAGE="$(mktemp -d)"
APP="$STAGE/DynamicIsland.app"
DEST="$HOME/Applications/DynamicIsland.app"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/DynamicIsland "$APP/Contents/MacOS/DynamicIsland"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/mediaremote.pl "$APP/Contents/Resources/mediaremote.pl"

# Мост к MediaRemote (запускается внутри /usr/bin/perl, поэтому нужен и arm64e)
clang -dynamiclib -fobjc-arc -O2 -arch arm64 -arch arm64e -mmacosx-version-min=15.0 \
    -framework Foundation -framework AppKit \
    Support/MediaRemoteBridge.m -o "$APP/Contents/Resources/MediaRemoteBridge.dylib" 2>&1 \
    | grep -v unstable || true

# Постоянный локальный сертификат: с ним macOS узнаёт остров после пересборки
# и не сбрасывает разрешения (Универсальный доступ). Без него — подпись ad-hoc.
IDENTITY="DynamicIsland Local"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then SIGN="$IDENTITY"; else SIGN="-"; fi

xattr -cr "$APP"
codesign --force --sign - "$APP/Contents/Resources/MediaRemoteBridge.dylib" >/dev/null
codesign --force --sign "$SIGN" "$APP" >/dev/null
echo "Подпись: $SIGN"

LABEL="local.dynamicisland.app"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"

if [[ "${1:-}" == "--run" ]]; then
    launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
    pkill -x DynamicIsland 2>/dev/null || true
    sleep 0.5
fi

mkdir -p "$HOME/Applications"
rm -rf "$DEST"
ditto "$APP" "$DEST"
rm -rf "$STAGE"
echo "Установлено: $DEST"

if [[ "${1:-}" == "--run" ]]; then
    if [[ -f "$AGENT" ]]; then
        # Автозапуск включён — запускаем через launchd, чтобы работал перезапуск после сбоя.
        launchctl bootstrap "gui/$UID" "$AGENT"
        echo "Запущено через launchd (автозапуск включён)"
    else
        open "$DEST"
    fi
fi
