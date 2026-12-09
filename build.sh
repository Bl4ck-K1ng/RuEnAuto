#!/bin/bash
# Собирает прототип «RU/EN Auto», проверяет его и устанавливает
# в ~/Library/Input Methods (права администратора не нужны).
set -euo pipefail
cd "$(dirname "$0")"
# Системные утилиты вызываются по полному пути: в PATH могут быть их сторонние версии.

NAME="RuEnAuto"
APP="build/$NAME.app"
DEST="$HOME/Library/Input Methods"

echo "==> 1/4 Компиляция"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -module-name "$NAME" \
    -framework Cocoa -framework InputMethodKit -framework Carbon \
    Sources/*.swift -o "$APP/Contents/MacOS/$NAME"
cp Info.plist "$APP/Contents/Info.plist"
/usr/bin/plutil -lint "$APP/Contents/Info.plist" > /dev/null
cp Resources/* "$APP/Contents/Resources/"
/usr/bin/xattr -cr "$APP" 2> /dev/null || true
/usr/bin/codesign --force --sign - "$APP"

echo "==> 2/4 Самопроверка"
"$APP/Contents/MacOS/$NAME" --selftest

echo "==> 3/4 Установка в $DEST"
/usr/bin/pkill -x "$NAME" 2> /dev/null || true
mkdir -p "$DEST"
rm -rf "$DEST/$NAME.app"
cp -R "$APP" "$DEST/"

echo "==> 4/4 Регистрация источника ввода"
"$DEST/$NAME.app/Contents/MacOS/$NAME" --register

echo
echo "Готово: $DEST/$NAME.app"
