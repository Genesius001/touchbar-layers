#!/bin/bash
# One-time setup behind "Connect Cursor…" in the menu. The app asks for consent first and follows the step names printed here.
# Exit codes: 0 connected, 10 tool not installed, 11 not signed in, 12 usage could not be read.
set -uo pipefail
SUPPORT="$HOME/Library/Application Support/touchbar-layers"
CLI="$HOME/.local/bin/cursor-agent"

login=
trap '[ -n "$login" ] && kill $login 2>/dev/null; exit 1' TERM   # the window was closed

echo install
if [ ! -x "$CLI" ]; then
  tmp="$(mktemp)" && curl -fsSL https://cursor.com/install -o "$tmp" && /bin/bash "$tmp" >/dev/null 2>&1
  rm -f "$tmp"
  [ -x "$CLI" ] || exit 10
fi

signed_in() { "$CLI" status 2>/dev/null | grep -q 'Logged in as'; }
echo login
if ! signed_in; then
  "$CLI" login >/dev/null 2>&1 &   # opens the browser and waits for the user
  login=$!
  for _ in $(seq 150); do kill -0 $login 2>/dev/null || break; sleep 2; done
  kill $login 2>/dev/null; login=
  signed_in || exit 11
fi

echo usage
# --trust: the consent in the app covers this one empty folder.
/usr/bin/python3 -I "$(dirname "$0")/cursor-usage.py" "$CLI" --trust >/dev/null || exit 12
touch "$SUPPORT/cursor-connected"
