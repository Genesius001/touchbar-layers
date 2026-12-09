#!/bin/bash
# Запускает Claude Code, который уже лежит внутри приложения Claude (отдельно ничего не ставим).
# Берём самую новую версию из папки приложения.
base="$HOME/Library/Application Support/Claude/claude-code"
bin=$(ls -d "$base"/*/*/claude.app/Contents/MacOS/claude 2>/dev/null | sort -V | tail -1)
[ -x "$bin" ] || bin="$HOME/Library/Application Support/Claude/claude-code-fixed/a/claude.app/Contents/MacOS/claude"
[ -x "$bin" ] || { echo "Claude Code не найден внутри приложения Claude. Откройте приложение Claude один раз и повторите." >&2; exit 1; }
exec "$bin" "$@"
