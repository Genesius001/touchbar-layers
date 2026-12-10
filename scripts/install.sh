#!/bin/bash
# Установка TouchBar Layers. Повторный запуск безопасен: обновляет файлы, свои настройки не трогает.
# Штатный Touch Bar остаётся как есть: приложение только добавляет кнопку TBL в Control Strip.
#
#   ./scripts/install.sh                    установить или обновить (изменённую вами раскладку profiles.json не трогает)
#   ./scripts/install.sh --reset-profiles   заодно вернуть стандартную раскладку из config/
#
# Что ставится (всё только в домашней папке пользователя):
#   ~/Library/Application Support/touchbar-layers/   приложение, рабочая копия сборщика, настройки
#   ~/Library/LaunchAgents/com.touchbarlayers.*.plist   автозапуск: приложение, сборщик, проверка Claude
#   ~/.local/bin/claude                                 команда для Claude Code из приложения Claude
#   ~/.claude/settings.json → statusLine                строка состояния Claude Code (остаток лимитов)
# Если стояла старая версия (кнопки Fn), её настройки Touch Bar и кнопки Fn один раз откатываются (restore-touchbar.sh).
# Откат: ./scripts/uninstall.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SUPPORT="$HOME/Library/Application Support/touchbar-layers"
RUNTIME="$SUPPORT/runtime"
APP="$SUPPORT/TouchBarLayers.app"
AGENTS="$HOME/Library/LaunchAgents"
# Node.js: TBL_NODE, затем обычные места установки, затем PATH.
NODE="${TBL_NODE:-}"
if [ -z "$NODE" ]; then
  for c in "$HOME/.local/node/bin/node" /opt/homebrew/bin/node /usr/local/bin/node; do [ -x "$c" ] && { NODE="$c"; break; }; done
fi
[ -n "$NODE" ] || NODE="$(command -v node || true)"
# Готовое приложение из релиза (prebuilt/) ставим без сборки; иначе собираем из исходников.
PREBUILT="$ROOT/prebuilt/TouchBarLayers.app"
UIDN="$(id -u)"
say() { printf '• %s\n' "$*"; }

[ -n "$NODE" ] && [ -x "$NODE" ] || { echo "Не найден Node.js 18+. Поставьте Node (например, с nodejs.org) или укажите путь в TBL_NODE." >&2; exit 1; }
[ -x /usr/bin/python3 ] || { echo "Не найден /usr/bin/python3 (ставится вместе с Xcode Command Line Tools)." >&2; exit 1; }
[ -d "$PREBUILT" ] || command -v swiftc >/dev/null || { echo "Не найден swiftc (нужен Xcode или Command Line Tools)." >&2; exit 1; }

mkdir -p "$SUPPORT/bin" "$SUPPORT/probe" "$AGENTS" "$HOME/Library/Logs"

# 1. Приложение.
if [ -d "$PREBUILT" ]; then
  say "приложение: готовая сборка из релиза"
  rm -rf "$APP.new" && cp -R "$PREBUILT" "$APP.new"
else
  say "сборка приложения"
  "$ROOT/scripts/build-app.sh" >/dev/null
  rm -rf "$APP.new" && cp -R "$ROOT/build/TouchBarLayers.app" "$APP.new"
fi

# 2. Рабочая копия сборщика и скриптов (папку проекта после установки можно двигать).
say "копирование файлов"
rm -rf "$RUNTIME.new" && mkdir -p "$RUNTIME.new/scripts" "$RUNTIME.new/config"
cp -R "$ROOT/ai-quota.mjs" "$ROOT/lib" "$RUNTIME.new/"
cp "$ROOT/config/settings.json" "$ROOT/config/profiles.json" "$RUNTIME.new/config/"
cp "$ROOT"/scripts/{claude-probe.py,claude-statusline.mjs,claude-cli.sh} "$RUNTIME.new/scripts/"
cp "$ROOT/scripts/claude-statusline.mjs" "$SUPPORT/bin/"
[ -f "$SUPPORT/settings.json" ] || cp "$ROOT/config/settings.json" "$SUPPORT/settings.json"
# Свою раскладку не затираем: стандартную кладём, только если своей нет (или по --reset-profiles).
# A layout that still equals the default of the installed version was never edited, so it gets the new default.
if [ ! -f "$SUPPORT/profiles.json" ] || [ "${1:-}" = "--reset-profiles" ] || cmp -s "$RUNTIME/config/profiles.json" "$SUPPORT/profiles.json"; then cp "$ROOT/config/profiles.json" "$SUPPORT/profiles.json"; fi

# 3. Останавливаем старые агенты, подменяем файлы, запускаем заново.
#    Если дальше что-то сломается, агенты всё равно поднимутся (trap), чтобы Touch Bar не остался без приложения.
# Какие агенты запускать. Проверку Claude включаем, только если строка состояния Claude Code наша (см. шаг 5).
AGENT_LIST="quota app"
start_agents() {
  for a in $AGENT_LIST; do
    launchctl enable "gui/$UIDN/com.touchbarlayers.$a" 2>/dev/null || true # агент мог быть отключён раньше, тогда bootstrap падает
    launchctl bootstrap "gui/$UIDN" "$AGENTS/com.touchbarlayers.$a.plist" 2>/dev/null || true
  done
}
# Проверяем, что агенты действительно запущены: иначе сообщаем об ошибке и выходим с ненулевым кодом.
verify_agents() {
  local bad=""
  for a in $AGENT_LIST; do launchctl print "gui/$UIDN/com.touchbarlayers.$a" >/dev/null 2>&1 || bad="$bad $a"; done
  if [ -n "$bad" ]; then
    echo "Ошибка: не запустились фоновые процессы:$bad. Журналы: ~/Library/Logs/touchbar-layers-*.log" >&2
    return 1
  fi
}
trap 'echo "Ошибка установки, возвращаю фоновые процессы" >&2; start_agents' ERR
AGENT_LIST="quota app claude-probe"  # если что-то сломается до шага 6, поднимем то, что было
for a in app quota claude-probe; do launchctl bootout "gui/$UIDN/com.touchbarlayers.$a" 2>/dev/null || true; done
rm -rf "$APP" "$RUNTIME"; mv "$APP.new" "$APP"; mv "$RUNTIME.new" "$RUNTIME"

render() { sed -e "s#__NODE__#$NODE#g" -e "s#__DIR__#$RUNTIME#g" -e "s#__APP__#$APP#g" -e "s#__HOME__#$HOME#g" "$1" > "$2"; }
for a in app quota claude-probe; do render "$ROOT/com.touchbarlayers.$a.plist" "$AGENTS/com.touchbarlayers.$a.plist"; done

# 4. Миграция со старой версии: возвращаем настройки Touch Bar и убираем кнопки Fn, один раз.
#    Приложение уже остановлено (шаг 3): при запуске оно переписывает эти настройки.
if [ -f "$SUPPORT/quick-actions.json" ]; then
  say "старая версия: возвращаю настройки Touch Bar и убираю кнопки Fn"
  /bin/bash "$ROOT/scripts/restore-touchbar.sh"
  rm -f "$SUPPORT/quick-actions.json" "$SUPPORT/state.json" "$SUPPORT/bin/tbl-switch.sh"
fi

# 5. Команда claude и строка состояния Claude Code.
CL="$HOME/.local/bin/claude"
if [ ! -e "$CL" ] || grep -q "touchbar-layers\|Claude Code, который уже лежит" "$CL" 2>/dev/null; then
  mkdir -p "$HOME/.local/bin"; cp "$ROOT/scripts/claude-cli.sh" "$CL"; chmod +x "$CL"
fi
# Необязательный шаг: если настройки Claude Code повреждены или строка состояния чужая, лимиты Claude
# не собираем и фоновую проверку не включаем (иначе она тратила бы лимит впустую).
AGENT_LIST="quota app"
CLAUDE_RC=0
/usr/bin/python3 -I - "$NODE" "$SUPPORT/bin/claude-statusline.mjs" <<'PY' || CLAUDE_RC=$?   # "||" keeps the ERR trap quiet; "set +e" does not
import json, os, sys, shutil
p = os.path.expanduser('~/.claude/settings.json')
d = json.load(open(p)) if os.path.exists(p) else {}
cmd = f'"{sys.argv[1]}" "{sys.argv[2]}"'
cur = (d.get('statusLine') or {}).get('command', '')
if cur and 'touchbar-layers' not in cur:
    print('• строка состояния Claude Code уже занята другой командой: не трогаю, плитка Claude будет пустой')
    sys.exit(3)
elif cur != cmd:
    if os.path.exists(p) and not os.path.exists(p + '.tbl-backup'): shutil.copy(p, p + '.tbl-backup')
    os.makedirs(os.path.dirname(p), exist_ok=True)
    d['statusLine'] = {'type': 'command', 'command': cmd}
    json.dump(d, open(p, 'w'), indent=2)
    print('• строка состояния Claude Code подключена')
PY
case $CLAUDE_RC in
  0) AGENT_LIST="quota app claude-probe" ;;
  3) rm -f "$AGENTS/com.touchbarlayers.claude-probe.plist" ;;
  *) rm -f "$AGENTS/com.touchbarlayers.claude-probe.plist"
     say "не удалось подключить строку состояния Claude Code (проверьте ~/.claude/settings.json); проверка Claude выключена, остальное установлено" ;;
esac

# 6. Запуск.
trap - ERR
start_agents
verify_agents || exit 1
say "готово. Нажмите TBL в Control Strip. Если кнопки нет: Системные настройки → Клавиатура → Настройки Touch Bar → Показывать Control Strip."
