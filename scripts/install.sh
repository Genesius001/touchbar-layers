#!/bin/bash
# Установка TouchBar Layers. Повторный запуск безопасен: обновляет файлы, галочки в настройках не сбрасывает,
# если названия кнопок Fn не менялись.
#
#   ./scripts/install.sh                    установить или обновить (свою раскладку profiles.json не трогает)
#   ./scripts/install.sh --reset-profiles   заодно вернуть стандартную раскладку из config/
#
# Что ставится (всё только в домашней папке пользователя):
#   ~/Library/Application Support/touchbar-layers/   приложение, рабочая копия сборщика, настройки, резервная копия настроек Fn
#   ~/Library/LaunchAgents/com.touchbarlayers.*.plist   автозапуск: приложение, сборщик, проверка Claude
#   ~/Library/Services/<кнопки Fn>.workflow             быстрые действия меню Fn
#   ~/.local/bin/claude                                 команда для Claude Code из приложения Claude
#   ~/.claude/settings.json → statusLine                строка состояния Claude Code (остаток лимитов)
# Откат: ./scripts/uninstall.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SUPPORT="$HOME/Library/Application Support/touchbar-layers"
RUNTIME="$SUPPORT/runtime"
APP="$SUPPORT/TouchBarLayers.app"
AGENTS="$HOME/Library/LaunchAgents"
NODE="${TBL_NODE:-$HOME/.local/node/bin/node}"
UIDN="$(id -u)"
say() { printf '• %s\n' "$*"; }

[ -x "$NODE" ] || { echo "Не найден Node.js ($NODE). Поставьте Node или укажите путь в TBL_NODE." >&2; exit 1; }
[ -x /usr/bin/python3 ] || { echo "Не найден /usr/bin/python3 (ставится вместе с Xcode Command Line Tools)." >&2; exit 1; }
command -v swiftc >/dev/null || { echo "Не найден swiftc (нужен Xcode или Command Line Tools)." >&2; exit 1; }

mkdir -p "$SUPPORT/bin" "$SUPPORT/backup" "$AGENTS" "$HOME/Library/Logs"

# 1. Резервная копия штатных настроек Fn — один раз, до первых изменений.
BK="$SUPPORT/backup/touchbar.agent.plist"
if [ ! -f "$BK" ]; then
  defaults export com.apple.touchbar.agent "$BK" 2>/dev/null || /usr/bin/python3 -I -c "import plistlib;plistlib.dump({},open('$BK','wb'))"
  say "сохранены исходные настройки Touch Bar"
fi

# 2. Приложение.
say "сборка приложения"
"$ROOT/scripts/build-app.sh" >/dev/null
rm -rf "$APP.new" && cp -R "$ROOT/build/TouchBarLayers.app" "$APP.new"

# 3. Рабочая копия сборщика и скриптов (папку проекта после установки можно двигать).
say "копирование файлов"
rm -rf "$RUNTIME.new" && mkdir -p "$RUNTIME.new/scripts" "$RUNTIME.new/config"
cp -R "$ROOT/ai-quota.mjs" "$ROOT/lib" "$RUNTIME.new/"
cp "$ROOT/config/settings.json" "$ROOT/config/profiles.json" "$RUNTIME.new/config/"
cp "$ROOT"/scripts/{claude-probe.py,claude-statusline.mjs,claude-cli.sh,tbl-switch.sh,make-quick-actions.mjs} "$RUNTIME.new/scripts/"
cp "$ROOT/scripts/claude-statusline.mjs" "$SUPPORT/bin/"
[ -f "$SUPPORT/settings.json" ] || cp "$ROOT/config/settings.json" "$SUPPORT/settings.json"

# 4. Останавливаем старые агенты, подменяем файлы, запускаем заново.
#    Если дальше что-то сломается, агенты всё равно поднимутся (trap), чтобы Touch Bar не остался без приложения.
start_agents() { for a in quota claude-probe app; do launchctl bootstrap "gui/$UIDN" "$AGENTS/com.touchbarlayers.$a.plist" 2>/dev/null || true; done; }
trap 'echo "Ошибка установки, возвращаю фоновые процессы" >&2; start_agents' ERR
for a in app quota claude-probe; do launchctl bootout "gui/$UIDN/com.touchbarlayers.$a" 2>/dev/null || true; done
rm -rf "$APP" "$RUNTIME"; mv "$APP.new" "$APP"; mv "$RUNTIME.new" "$RUNTIME"

render() { sed -e "s#__NODE__#$NODE#g" -e "s#__DIR__#$RUNTIME#g" -e "s#__APP__#$APP#g" -e "s#__HOME__#$HOME#g" "$1" > "$2"; }
for a in app quota claude-probe; do render "$ROOT/com.touchbarlayers.$a.plist" "$AGENTS/com.touchbarlayers.$a.plist"; done

# 5. Кнопки меню Fn (не трогает уже существующие одинаковые — галочки сохраняются).
say "кнопки меню Fn"
"$NODE" "$RUNTIME/scripts/make-quick-actions.mjs" "$@"

# 6. Команда claude и строка состояния Claude Code.
CL="$HOME/.local/bin/claude"
if [ ! -e "$CL" ] || grep -q "touchbar-layers\|Claude Code, который уже лежит" "$CL" 2>/dev/null; then
  mkdir -p "$HOME/.local/bin"; cp "$ROOT/scripts/claude-cli.sh" "$CL"; chmod +x "$CL"
fi
# Необязательный шаг: если настройки Claude Code повреждены, предупреждаем и идём дальше.
/usr/bin/python3 -I - "$NODE" "$SUPPORT/bin/claude-statusline.mjs" <<'PY' || say "не удалось подключить строку состояния Claude Code (проверьте ~/.claude/settings.json); остальное установлено"
import json, os, sys, shutil
p = os.path.expanduser('~/.claude/settings.json')
d = json.load(open(p)) if os.path.exists(p) else {}
cmd = f'"{sys.argv[1]}" "{sys.argv[2]}"'
cur = (d.get('statusLine') or {}).get('command', '')
if cur and 'touchbar-layers' not in cur:
    print('• строка состояния Claude Code уже занята другой командой — не трогаю')
elif cur != cmd:
    if os.path.exists(p) and not os.path.exists(p + '.tbl-backup'): shutil.copy(p, p + '.tbl-backup')
    os.makedirs(os.path.dirname(p), exist_ok=True)
    d['statusLine'] = {'type': 'command', 'command': cmd}
    json.dump(d, open(p, 'w'), indent=2)
    print('• строка состояния Claude Code подключена')
PY

# 7. Запуск.
trap - ERR
start_agents
say "готово. Если появились новые кнопки Fn, включите их: Системные настройки → Основные → Объекты входа и расширения → Расширения → Быстрые действия → Touch Bar."
