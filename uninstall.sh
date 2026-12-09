#!/bin/bash
# Удаляет прототип «RU/EN Auto».
set -euo pipefail
NAME="RuEnAuto"
/usr/bin/pkill -x "$NAME" 2> /dev/null || true
rm -rf "$HOME/Library/Input Methods/$NAME.app"
rm -rf "$HOME/Library/Application Support/RuEnAuto"  # выученные слова (сборка 5)
/usr/bin/defaults delete dev.ruenauto.inputmethod.RuEnAuto 2> /dev/null || true
echo "Удалено. Если «RU/EN Auto» остался в списке источников ввода, уберите его в Системных настройках → Клавиатура."
