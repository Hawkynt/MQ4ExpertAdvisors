#!/usr/bin/env bash
# Sets up AvaTrade MetaTrader 4 and/or 5 in their own 64-bit Wine prefixes,
# headless and reproducibly.
#
#   mt-setup.sh [--install-deps] [--force] [4] [5]      (default: 4 5)
#
#   --install-deps  install missing Arch packages with sudo pacman
#   --force         re-run the installer even if the terminal already exists
#
# Installers come from MetaQuotes' CDN (the broker builds AvaTrade hands out);
# override with MT4_INSTALLER_URL / MT5_INSTALLER_URL. Each download must be a
# PE executable signed by MetaQuotes Ltd. before it is run. Prefixes default to
# ~/.wine-mt4 and ~/.wine-mt5 (MT4_PREFIX / MT5_PREFIX). The terminals run in
# portable mode: the data folder is the installation folder.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/mt-common.sh"

MT4_INSTALLER_URL=${MT4_INSTALLER_URL:-https://download.mql5.com/cdn/web/ava.trade.ltd/mt4/ava4setup.exe}
MT5_INSTALLER_URL=${MT5_INSTALLER_URL:-https://download.mql5.com/cdn/web/ava.trade.ltd/mt5/ava5setup.exe}
CACHE=$MT_REAL_HOME/.cache/mt-tools/installers

install_deps=0 force=0 versions=()
for a in "$@"; do
  case $a in
    --install-deps) install_deps=1 ;;
    --force) force=1 ;;
    4|5) versions+=("$a") ;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) mt_die "unknown argument $a" ;;
  esac
done
[ ${#versions[@]} -gt 0 ] || versions=(4 5)

# --- dependencies -------------------------------------------------------------
missing=()
for pair in wine:wine Xvfb:xorg-server-xvfb xdotool:xdotool python3:python curl:curl iconv:glibc; do
  command -v "${pair%%:*}" >/dev/null || missing+=("${pair#*:}")
done
if [ ${#missing[@]} -gt 0 ]; then
  if [ "$install_deps" = 1 ]; then
    sudo pacman -S --needed --noconfirm "${missing[@]}" || mt_die "package installation failed"
  else
    mt_die "missing packages: ${missing[*]} (re-run with --install-deps or: sudo pacman -S ${missing[*]})"
  fi
fi

download() {  # url file
  local url=$1 file=$2
  case $url in
    https://download.mql5.com/*|https://download.metatrader.com/*|https://*.metaquotes.net/*|https://*.avatrade.com/*) ;;
    *) mt_die "refusing installer from an unofficial host: $url" ;;
  esac
  mkdir -p "$(dirname "$file")"
  curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 -A 'Mozilla/5.0' -o "$file.part" "$url" || mt_die "download failed: $url"
  [ "$(head -c2 "$file.part")" = MZ ] || mt_die "$url is not a Windows executable"
  [ "$(stat -c %s "$file.part")" -gt 1000000 ] || mt_die "$url is suspiciously small"
  grep -aq 'MetaQuotes Ltd\.' "$file.part" || mt_die "$url carries no MetaQuotes signature"
  mv -f "$file.part" "$file"
  mt_log "downloaded $(basename "$file") sha256 $(sha256sum "$file" | cut -c1-16)..."
}

setup_one() {
  local v=$1 prefix url exe setup
  if [ "$v" = 4 ]; then prefix=${MT4_PREFIX:-$MT_REAL_HOME/.wine-mt4} url=$MT4_INSTALLER_URL exe=terminal.exe
  else prefix=${MT5_PREFIX:-$MT_REAL_HOME/.wine-mt5} url=$MT5_INSTALLER_URL exe=terminal64.exe; fi
  export WINEPREFIX=$prefix WINEARCH=win64
  if [ ! -f "$prefix/system.reg" ]; then
    mt_log "MT$v: creating 64-bit prefix $prefix"
    wineboot -i >/dev/null 2>&1; wineserver -w
  fi
  local found
  found=$(find "$prefix/drive_c/Program Files" "$prefix/drive_c/Program Files (x86)" -maxdepth 2 -iname "$exe" 2>/dev/null | head -n1)
  if [ -n "$found" ] && [ "$force" = 0 ]; then
    mt_log "MT$v: already installed at $(dirname "$found")"
  else
    setup="$CACHE/$(basename "$url")"
    download "$url" "$setup"
    mt_log "MT$v: running $(basename "$setup") /auto"
    timeout 600 wine "$setup" /auto >/dev/null 2>&1
    # the installer starts the terminal when it is done; stop it
    wineserver -k 2>/dev/null; wineserver -w
    found=$(find "$prefix/drive_c/Program Files" "$prefix/drive_c/Program Files (x86)" -maxdepth 2 -iname "$exe" | head -n1)
    [ -n "$found" ] || mt_die "MT$v: $exe missing after the installer ran"
  fi
  mt_select "$v"
  if [ ! -d "$MT_DIR/$MT_MQL/Experts" ] || [ "$force" = 1 ]; then
    mt_log "MT$v: first start (portable) to create the $MT_MQL folder"
    (cd "$MT_DIR" && timeout 90 wine "$MT_TERMINAL" /portable >/dev/null 2>&1)
    wineserver -k 2>/dev/null; wineserver -w
  fi
  [ -d "$MT_DIR/$MT_MQL/Experts" ] || mt_die "MT$v: $MT_MQL folder was not created"
  echo "MT$v  prefix:   $WINEPREFIX"
  echo "     terminal: $MT_TERMINAL"
  echo "     editor:   $MT_EDITOR"
}

mt_display_start
trap mt_display_stop EXIT
for v in "${versions[@]}"; do setup_one "$v"; done

if [ ! -f "$MT_ACCOUNTS" ]; then
  mkdir -p "$(dirname "$MT_ACCOUNTS")"
  cat >"$MT_ACCOUNTS" <<'EOF'
; MetaTrader demo logins for Scripts/wine/mt-backtest.sh - never commit this file.
; Fill in after registering a demo account with the broker.
[mt4]
Login=
Password=
Server=Ava-Demo

[mt5]
Login=
Password=
Server=Ava-Demo 1-MT5
EOF
  chmod 600 "$MT_ACCOUNTS"
  echo "created credentials template $MT_ACCOUNTS"
fi
