#!/bin/bash
# Запускает Claude Code, который уже лежит внутри приложения Claude (отдельно ничего не ставим).
# Берём самую новую версию из папки приложения.
base="$HOME/Library/Application Support/Claude/claude-code"
bin=$(ls -d "$base"/*/*/claude.app/Contents/MacOS/claude 2>/dev/null | sort -V | tail -1)
[ -x "$bin" ] || bin="$HOME/Library/Application Support/Claude/claude-code-fixed/a/claude.app/Contents/MacOS/claude"
[ -x "$bin" ] || {
  # This file is copied to ~/.local/bin, so the texts come from the installed app.
  tbl="$HOME/Library/Application Support/touchbar-layers"; TBL_RES="$tbl/TouchBarLayers.app/Contents/Resources"
  if [ -f "$tbl/runtime/scripts/l10n.sh" ]; then . "$tbl/runtime/scripts/l10n.sh"; t claude_missing >&2
  else echo "Claude Code was not found. Open the Claude app once and try again." >&2; fi
  exit 1
}
exec "$bin" "$@"
