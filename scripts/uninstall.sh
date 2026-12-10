#!/bin/bash
# Полный откат TouchBar Layers: убирает всё, что поставил install.sh. Если на Маке стояла старая версия (с кнопками Fn),
# заодно возвращает исходные настройки Touch Bar.
#
#   ./scripts/uninstall.sh --dry-run   только показать, что будет сделано
#   ./scripts/uninstall.sh             выполнить
#
# Не трогает: Node.js (~/.local/node), вход в Claude Code, разрешение на геолокацию в Системных настройках
# (его можно снять вручную: Конфиденциальность и безопасность → Службы геолокации), папку проекта.
set -uo pipefail

DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
DRYARG=(); [ $DRY = 1 ] && DRYARG=(--dry-run)
SUPPORT="$HOME/Library/Application Support/touchbar-layers"
UIDN="$(id -u)"
do_() { if [ $DRY = 1 ]; then printf '  [--dry-run] %s\n' "$*"; else eval "$@"; fi; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TBL_RES="$ROOT/app/Resources"; . "$ROOT/scripts/l10n.sh"
say() { printf '• '; t "$@"; }

say stopping
for a in app claude-probe quota; do
  do_ "launchctl bootout gui/$UIDN/com.touchbarlayers.$a 2>/dev/null || true"
  do_ "rm -f '$HOME/Library/LaunchAgents/com.touchbarlayers.$a.plist'"
done

# Настройки Touch Bar меняли только старые версии; новая установка их не трогает, значит и откатывать нечего.
if [ -f "$SUPPORT/quick-actions.json" ]; then
  /bin/bash "$(dirname "$0")/restore-touchbar.sh" ${DRYARG[@]+"${DRYARG[@]}"}
fi

say removing
do_ "/usr/bin/python3 -I -c \"import json,os;p=os.path.expanduser('~/.claude/settings.json');d=json.load(open(p)) if os.path.exists(p) else {};c=(d.get('statusLine') or {}).get('command','');(d.pop('statusLine',None),json.dump(d,open(p,'w'),indent=2)) if 'touchbar-layers' in c else None\""
CL="$HOME/.local/bin/claude"
grep -q "Claude Code, который уже лежит" "$CL" 2>/dev/null && do_ "rm -f '$CL'"

do_ "rm -rf '$SUPPORT' '$HOME/Library/Caches/touchbar-layers'"
do_ "rm -f '$HOME'/Library/Logs/touchbar-layers-*.log"
do_ "defaults delete com.touchbarlayers.app 2>/dev/null || true" # the language picked in the menu

[ $DRY = 1 ] && say dry_done || say removed
