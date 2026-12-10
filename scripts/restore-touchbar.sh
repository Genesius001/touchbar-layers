#!/bin/bash
# Откат изменений старых версий (до слоя TBL в Control Strip): штатные настройки Touch Bar и кнопки Fn.
# Зовут uninstall.sh и install.sh (только если найден старый install). Приложение к этому моменту должно быть остановлено:
# оно переписывает настройки при запуске.
#
#   ./scripts/restore-touchbar.sh --dry-run   только показать
set -uo pipefail

DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
SUPPORT="$HOME/Library/Application Support/touchbar-layers"
do_() { if [ $DRY = 1 ]; then printf '  [пробно] %s\n' "$*"; else eval "$@"; fi; }
say() { printf '• %s\n' "$*"; }
RC=0

say "возвращаю штатные настройки Touch Bar и Fn"
BK="$SUPPORT/backup/touchbar.agent.plist"
DRYFLAG=$DRY BK="$BK" /usr/bin/python3 -I - <<'PY'
# Возвращаем ровно то, что было до установки: ключ был — пишем его, ключа не было — удаляем.
import os, plistlib, subprocess
dry = os.environ['DRYFLAG'] == '1'; bk = os.environ['BK']
if os.path.exists(bk):
    d = plistlib.load(open(bk, 'rb'))
else:  # No backup: drop both keys so macOS uses its defaults. Writing 'app' would hide the Control Strip.
    d = {}
def run(*cmd):
    print(('  [пробно] ' if dry else '  ') + ' '.join(cmd))
    if not dry: subprocess.run(cmd, stderr=subprocess.DEVNULL)
for key in ('PresentationModeGlobal', 'PresentationModeFnModes'):
    if key not in d:
        run('defaults', 'delete', 'com.apple.touchbar.agent', key)
    elif isinstance(d[key], dict):
        run('defaults', 'delete', 'com.apple.touchbar.agent', key)
        run('defaults', 'write', 'com.apple.touchbar.agent', key, '-dict', *[x for kv in d[key].items() for x in kv])
    else:
        run('defaults', 'write', 'com.apple.touchbar.agent', key, str(d[key]))
PY
[ $? = 0 ] || RC=1

say "удаляю кнопки меню Fn"
TITLES=()
for wf in "$HOME/Library/Services"/*.workflow; do
  [ -e "$wf" ] || continue
  # Свои узнаём по содержимому, не по названию: рядом лежат чужие быстрые действия.
  if grep -q "touchbar-layers/bin/tbl-switch.sh" "$wf/Contents/document.wflow" 2>/dev/null; then
    TITLES+=("$(/usr/bin/plutil -extract NSServices.0.NSMenuItem.default raw "$wf/Contents/Info.plist" 2>/dev/null)")
    do_ "rm -rf '$wf'"
  fi
done
# Записи о кнопках в списке служб macOS: только точные названия наших кнопок (текущие и из списка quick-actions.json).
DRYFLAG=$DRY MANIFEST="$SUPPORT/quick-actions.json" /usr/bin/python3 -I - ${TITLES[@]+"${TITLES[@]}"} <<'PY'
import os, plistlib, subprocess, sys
import json
if os.environ.get('DRYFLAG') == '1':
    print('  [пробно] убрать из списка служб записи наших кнопок')
    sys.exit(0)
titles = set(t for t in sys.argv[1:] if t)
try: titles |= set(json.load(open(os.environ['MANIFEST'])).get('titles', []))
except Exception: pass
raw = subprocess.run(['defaults', 'export', 'pbs', '-'], capture_output=True).stdout
d = plistlib.loads(raw); st = d.get('NSServicesStatus', {})
mid = lambda k: k[len('(null) - '):-len(' - runWorkflowAsService')]
gone = [k for k in st if k.startswith('(null) - ') and k.endswith(' - runWorkflowAsService') and mid(k) in titles]
for k in gone: del st[k]
subprocess.run(['defaults', 'import', 'pbs', '-'], input=plistlib.dumps(d), check=True)
print('  убрано записей из списка служб:', len(gone))
PY
[ $? = 0 ] || RC=1
do_ "/System/Library/CoreServices/pbs -flush"
do_ "killall ControlStrip 2>/dev/null || true"

# sudo из скрипта не запускаем: без этого восстановленные настройки не вступают в силу (проверено, killall ControlStrip мало).
say "чтобы настройки Touch Bar вступили в силу, выполните: sudo pkill TouchBarServer"
exit $RC
