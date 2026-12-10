# shellcheck shell=bash
# Shared helpers for the Wine-hosted MetaTrader tools. Source it, then call
# mt_select 4|5. Every path can be overridden from the environment:
#   MT4_PREFIX / MT5_PREFIX   Wine prefixes   (default ~/.wine-mt4, ~/.wine-mt5)
#   MT4_DIR / MT5_DIR         terminal folder inside the prefix (auto-detected)
#   MT_ACCOUNTS               login file      (default ~/.config/mt-demo/accounts.ini)
#   MT_DISPLAY                use this X display instead of a private Xvfb
# "~" is the account's passwd home, not $HOME, so a relocated $HOME still finds
# the prefixes.

MT_REAL_HOME=$(getent passwd "$(id -un)" | cut -d: -f6)
MT_REAL_HOME=${MT_REAL_HOME:-$HOME}
MT_ACCOUNTS=${MT_ACCOUNTS:-$MT_REAL_HOME/.config/mt-demo/accounts.ini}
MT_SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

export WINEDEBUG=${WINEDEBUG:--all}
# winebrowser is disabled so no terminal dialog can open web pages on the desktop.
export WINEDLLOVERRIDES=${WINEDLLOVERRIDES:-mscoree,mshtml=;winebrowser.exe=d}
# An English UI keeps the reports and logs parseable regardless of the desktop locale.
export LC_ALL=C.UTF-8 LANG=C.UTF-8

mt_die() { echo "error: $*" >&2; exit 2; }
mt_log() { echo "[$(date +%H:%M:%S)] $*" >&2; }

# mt_select 4|5 -> MT_VER WINEPREFIX MT_DIR MT_TERMINAL MT_EDITOR MT_MQL
mt_select() {
  MT_VER=$1
  local exe
  case $MT_VER in
    4) export WINEPREFIX=${MT4_PREFIX:-$MT_REAL_HOME/.wine-mt4}; MT_DIR=${MT4_DIR:-}; exe=terminal.exe; MT_MQL=MQL4 ;;
    5) export WINEPREFIX=${MT5_PREFIX:-$MT_REAL_HOME/.wine-mt5}; MT_DIR=${MT5_DIR:-}; exe=terminal64.exe; MT_MQL=MQL5 ;;
    *) mt_die "unknown MetaTrader version '$MT_VER' (use 4 or 5)" ;;
  esac
  [ -d "$WINEPREFIX/drive_c" ] || mt_die "no Wine prefix at $WINEPREFIX - run Scripts/wine/mt-setup.sh first"
  if [ -z "$MT_DIR" ]; then
    MT_DIR=$(find "$WINEPREFIX/drive_c/Program Files" "$WINEPREFIX/drive_c/Program Files (x86)" \
      -maxdepth 2 -iname "$exe" -printf '%h\n' 2>/dev/null | head -n1)
  fi
  [ -n "$MT_DIR" ] && [ -f "$MT_DIR/$exe" ] || mt_die "no $exe below $WINEPREFIX - run Scripts/wine/mt-setup.sh first"
  MT_TERMINAL="$MT_DIR/$exe"
  MT_EDITOR=$(find "$MT_DIR" -maxdepth 1 -iname 'metaeditor*.exe' | head -n1)
}

# MetaEditor cannot take a /compile: argument containing spaces under Wine, so
# folders are reached through space-free symlinks below C:\mqlsrc.
mt_alias_dir() {
  local dir id
  dir=$(realpath "$1")
  id="$(basename "$dir" | tr -c 'A-Za-z0-9._\n-' '_')-$(printf '%s' "$dir" | md5sum | cut -c1-8)"
  mkdir -p "$WINEPREFIX/drive_c/mqlsrc"
  ln -sfn "$dir" "$WINEPREFIX/drive_c/mqlsrc/$id"
  printf 'C:\\mqlsrc\\%s' "$id"
}

# Starts a private Xvfb unless MT_DISPLAY is set; stopped by mt_display_stop.
mt_display_start() {
  if [ -n "${MT_DISPLAY:-}" ]; then export DISPLAY=$MT_DISPLAY; return; fi
  command -v Xvfb >/dev/null || mt_die "Xvfb missing (pacman -S xorg-server-xvfb)"
  local fifo=$MT_REAL_HOME/.cache/mt-tools/xvfb.$$
  mkdir -p "$(dirname "$fifo")"
  rm -f "$fifo"; mkfifo "$fifo"
  Xvfb -displayfd 3 -screen 0 1280x1024x24 -nolisten tcp 3>"$fifo" >/dev/null 2>&1 &
  MT_XVFB_PID=$!
  local n
  read -r -t 30 n <"$fifo" || mt_die "Xvfb did not start"
  rm -f "$fifo"
  export DISPLAY=":$n"
}

mt_display_stop() {
  if [ -n "${MT_XVFB_PID:-}" ]; then kill "$MT_XVFB_PID" 2>/dev/null; wait "$MT_XVFB_PID" 2>/dev/null; MT_XVFB_PID=; fi
}

# One terminal/editor per prefix at a time (portable mode shares one data folder).
mt_lock() {
  exec 9>"$WINEPREFIX/.mt-tools.lock"
  flock -w "${1:-1800}" 9 || mt_die "prefix $WINEPREFIX is busy"
}

# mt_ini_get FILE SECTION KEY -> value (empty if missing)
mt_ini_get() {
  [ -f "$1" ] || return 0
  awk -F= -v s="[$2]" -v k="$3" '
    { sub(/\r$/, "") }
    /^\[/ { in_s = (tolower($0) == tolower(s)); next }
    in_s && $1 ~ "^[ \t]*" k "[ \t]*$" { v = substr($0, index($0, "=") + 1); gsub(/^[ \t]+|[ \t]+$/, "", v); print v; exit }
  ' "$1"
}

# Decodes a MetaQuotes log (UTF-16LE with BOM, or ANSI) to UTF-8 on stdout.
mt_cat_log() {
  if [ "$(head -c2 "$1" | od -An -tx1 | tr -d ' ')" = "fffe" ]; then
    iconv -f UTF-16 -t UTF-8 "$1" | tr -d '\r'
  else
    iconv -f WINDOWS-1252 -t UTF-8 "$1" | tr -d '\r'
  fi
}
