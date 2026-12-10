#!/bin/bash
# Localized script messages. Source it, set TBL_RES to a folder with *.lproj, then: t <key> [values for %s].
# Same language as the app: the one picked in its menu, else the system's, else English.
tbl_strings() {
  local l
  for l in $({ defaults read com.touchbarlayers.app AppleLanguages 2>/dev/null || defaults read -g AppleLanguages 2>/dev/null; } | tr -d '(),"') en; do
    case $l in zh-TW*|zh-HK*) l=zh-Hant ;; zh-CN*) l=zh-Hans ;; esac
    while :; do
      [ -f "$TBL_RES/$l.lproj/Installer.strings" ] && { printf '%s' "$TBL_RES/$l.lproj/Installer.strings"; return; }
      case $l in *-*) l=${l%-*} ;; *) break ;; esac
    done
  done
}
t() {
  local f key="$1"; shift
  [ -n "${TBL_STRINGS:-}" ] || TBL_STRINGS="$(tbl_strings)"
  f="$(/usr/bin/plutil -extract "$key" raw -o - "$TBL_STRINGS" 2>/dev/null)" || f="$key"
  printf "$f\n" "$@"
}
