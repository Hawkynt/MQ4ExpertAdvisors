#!/usr/bin/env bash
# Runs one Strategy Tester pass headless under Wine and summarises the report.
#
#   mt-backtest.sh --expert EA [options]
#
#   --expert EA        .mq4/.mq5 source (compiled first), .ex4/.ex5 binary, or the
#                      name of an expert already in the terminal's Experts folder
#   --mt 4|5           platform (default: from the expert's extension, else 4)
#   --symbol SYM       default EURUSD
#   --period TF        M1 M5 M15 M30 H1 H4 D1 W1 MN1 (default H1)
#   --from DATE        YYYY.MM.DD or YYYY-MM-DD (default: Jan 1st of last year)
#   --to DATE          (default: Dec 31st of last year)
#   --model M          MT4: 0|every-tick 1|control-points 2|open-prices (default 1)
#                      MT5: 0|every-tick 1|ohlc-m1 2|open-prices 4|real-ticks (default 1)
#   --deposit N        initial deposit (default 10000); --currency CUR (default USD)
#   --leverage N       MT5 only (default 100); MT4 uses the account/default leverage
#   --spread N         MT4 only: fixed spread in points, 0 = current (default 0)
#   --set FILE         input set (.set as saved by the tester)
#   --param K=V        override one input (repeatable)
#   --out DIR          report folder (default ./TestReports)
#   --name NAME        report base name (default <expert>_<symbol>_<period>_m<model>_<timestamp>)
#   --offline          ignore the credentials file (MT4 then tests without login)
#   --timeout SEC      give up and kill the terminal after SEC (default 3600)
#   --json             print the JSON summary instead of the text summary
#
# Credentials: [mt4]/[mt5] sections with Login, Password, Server in
# ~/.config/mt-demo/accounts.ini (MT_ACCOUNTS). MT4 tests fine without them;
# MT5 refuses to test until an account is configured.
# Output: <out>/<name>.htm (+ .gif/.png), <name>.json, <name>.log (tester journal).
# Exit: 0 report produced, 1 test ran but produced no report, 2 usage/setup error,
#       3 MT5 without account, 4 timeout, 5 no history in the tested range.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/mt-common.sh"

usage() { sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

expert= mt= symbol=EURUSD period=H1 from= to= model=1 deposit=10000 currency=USD leverage=100
spread=0 setfile= params=() out="$PWD/TestReports" name= offline=0 timeout=3600 json=0
while [ $# -gt 0 ]; do
  case $1 in
    --expert) expert=$2; shift 2 ;;
    --mt) mt=$2; shift 2 ;;
    --symbol) symbol=$2; shift 2 ;;
    --period) period=${2^^}; shift 2 ;;
    --from) from=${2//-/.}; shift 2 ;;
    --to) to=${2//-/.}; shift 2 ;;
    --model) model=$2; shift 2 ;;
    --deposit) deposit=$2; shift 2 ;;
    --currency) currency=$2; shift 2 ;;
    --leverage) leverage=$2; shift 2 ;;
    --spread) spread=$2; shift 2 ;;
    --set) setfile=$(realpath "$2"); shift 2 ;;
    --param) params+=(--param "$2"); shift 2 ;;
    --out) out=$2; shift 2 ;;
    --name) name=$2; shift 2 ;;
    --offline) offline=1; shift ;;
    --timeout) timeout=$2; shift 2 ;;
    --json) json=1; shift ;;
    -h|--help) usage ;;
    *) mt_die "unknown argument $1 (see --help)" ;;
  esac
done
[ -n "$expert" ] || usage
[ -z "$setfile" ] || [ -f "$setfile" ] || mt_die "set file not found: $setfile"
year=$(( $(date +%Y) - 1 ))
from=${from:-$year.01.01} to=${to:-$year.12.31}
[[ $from =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ && $to =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ ]] || mt_die "dates must be YYYY.MM.DD"

ext=${expert##*.}; ext=${ext,,}
if [ -z "$mt" ]; then
  case $ext in mq5|ex5) mt=5 ;; *) mt=4 ;; esac
fi
case $period in M1|M5|M15|M30|H1|H4|D1|W1) ;; MN|MN1) period=MN1 ;; *) mt_die "bad period $period" ;; esac
case $mt:${model,,} in
  *:0|*:every-tick) model=0 ;;
  4:1|4:control-points|5:1|5:ohlc-m1) model=1 ;;
  *:2|*:open-prices) model=2 ;;
  5:4|5:real-ticks) model=4 ;;
  *) mt_die "model '$model' not valid for MT$mt" ;;
esac

# --- expert binary ----------------------------------------------------------
base=$(basename "$expert"); base=${base%.*}
case $ext in
  mq4|mq5)
    [ -f "$expert" ] || mt_die "not found: $expert"
    mt_log "compiling $expert"
    "$MT_SCRIPT_DIR/mql-compile.sh" -q --mt "$mt" "$expert" || mt_die "compile failed"
    binary="${expert%.*}.ex$mt" ;;
  ex4|ex5) [ -f "$expert" ] || mt_die "not found: $expert"; binary=$expert ;;
  *) binary= ;;  # name of an expert already deployed in the terminal
esac

mt_select "$mt"
data=$MT_DIR
mkdir -p "$out" "$data/reports"
out=$(realpath "$out")
name=${name:-${base// /_}_${symbol}_${period}_m${model}_$(date +%Y%m%d-%H%M%S)}
if [ -n "$binary" ]; then
  cp -f "$binary" "$data/$MT_MQL/Experts/$base.ex$mt"
elif [ ! -f "$data/$MT_MQL/Experts/$base.ex$mt" ] && [ ! -f "$data/$MT_MQL/Experts/$expert" ]; then
  mt_die "expert '$expert' is neither a file nor deployed in $data/$MT_MQL/Experts"
fi

login=$(mt_ini_get "$MT_ACCOUNTS" "mt$mt" Login)
password=$(mt_ini_get "$MT_ACCOUNTS" "mt$mt" Password)
server=$(mt_ini_get "$MT_ACCOUNTS" "mt$mt" Server)
[ "$offline" = 1 ] && login=
if [ "$mt" = 5 ] && [ -z "$login" ]; then
  echo "MT5 refuses to test without an account ('tester not started because the account is not specified')." >&2
  echo "Put [mt5] Login/Password/Server into $MT_ACCOUNTS (see Scripts/wine/README.md)." >&2
  exit 3
fi

# --- tester configuration ----------------------------------------------------
crlf() { sed 's/$/\r/'; }
common=
if [ -n "$login" ]; then
  common=$(printf '[Common]\nLogin=%s\nPassword=%s\nServer=%s\nNewsEnable=false\n' "$login" "$password" "$server")
fi
if [ "$mt" = 4 ]; then
  inputs="$data/tester/$base.ini"
  mkdir -p "$data/tester"
  python3 -I "$MT_SCRIPT_DIR/mt_setfile.py" --mt 4 --out "$inputs" ${setfile:+--set "$setfile"} "${params[@]}" \
    --deposit "$deposit" --currency "$currency" >/dev/null || mt_die "cannot write inputs"
  cfg_rel="config\\mt-backtest.ini" cfg="$data/config/mt-backtest.ini"
  install -m 600 /dev/null "$cfg"  # may hold the password
  { [ -n "$common" ] && printf '%s\n' "$common"
    printf '%s\n' "[Tester]" "TestExpert=$base" "TestExpertParameters=$base.ini" "TestSymbol=$symbol" \
      "TestPeriod=$period" "TestModel=$model" "TestSpread=$spread" "TestOptimization=false" \
      "TestDateEnable=true" "TestFromDate=$from" "TestToDate=$to" "TestReport=reports\\$name" \
      "TestReplaceReport=true" "TestShutdownTerminal=true" "TestVisualEnable=false"
  } | crlf >>"$cfg"
  launch=("$MT_TERMINAL" /portable "$cfg_rel")
  journal_dir="$data/tester/logs"
else
  inputs="$data/MQL5/Profiles/Tester/$base.set"
  mkdir -p "$(dirname "$inputs")"
  python3 -I "$MT_SCRIPT_DIR/mt_setfile.py" --mt 5 --out "$inputs" ${setfile:+--set "$setfile"} "${params[@]}" >/dev/null \
    || mt_die "cannot write inputs"
  cfg_rel="Config\\mt-backtest.ini" cfg="$data/Config/mt-backtest.ini"
  install -m 600 /dev/null "$cfg"
  { printf '%s\n' "$common"
    printf '%s\n' "[Tester]" "Expert=$base.ex5" "ExpertParameters=$base.set" "Symbol=$symbol" "Period=$period" \
      "Model=$model" "ExecutionMode=0" "Optimization=0" "FromDate=$from" "ToDate=$to" "ForwardMode=0" \
      "Deposit=$deposit" "Currency=$currency" "Leverage=$leverage" "ProfitInPips=0" "Report=reports\\$name" \
      "ReplaceReport=1" "ShutdownTerminal=1" "Visual=0"
  } | crlf >>"$cfg"
  launch=("$MT_TERMINAL" /portable "/config:$cfg_rel")
  journal_dir="$data/logs"
fi

# --- run ----------------------------------------------------------------------
mt_lock "$timeout"
cleanup() { rm -f "$cfg"; mt_display_stop; }
trap cleanup EXIT
# report files the testers write: MT4 .htm/.gif, MT5 .htm/.xml plus its .png charts
report_suffixes=(.htm .html .xml .gif .png -holding.png -hst.png -mfemae.png)
for suffix in "${report_suffixes[@]}"; do rm -f "$data/reports/$name$suffix"; done
journal=$(ls -t "$journal_dir"/*.log 2>/dev/null | head -n1)
journal_lines=$( [ -n "$journal" ] && mt_cat_log "$journal" | wc -l || echo 0)
mt_display_start
account="no login"; [ -n "$login" ] && account="login $login@$server"
mt_log "MT$mt $base $symbol $period model $model $from..$to deposit $deposit ($account)"
started=$(date +%s)
(cd "$data" && exec wine "${launch[@]}" >/dev/null 2>&1) &
wine_pid=$!

# Without an account MT4 opens the "open an account" wizard and then the login
# dialog; both are modal and block the tester. Escape cancels each of them -
# only on the private Xvfb, never on a real desktop (MT_DISPLAY).
dismiss=0
if [ "$mt" = 4 ] && [ -z "$login" ]; then
  if [ -n "${MT_DISPLAY:-}" ]; then mt_log "close the account dialogs on $MT_DISPLAY by hand (Cancel twice)"; else dismiss=1; fi
fi
[ "$dismiss" = 1 ] && ! command -v xdotool >/dev/null && mt_log "warning: xdotool missing - start-up dialogs cannot be dismissed"
test_started() { find "$journal_dir" -name '*.log' -newermt "@$started" 2>/dev/null | grep -q .; }
status=0
while kill -0 "$wine_pid" 2>/dev/null; do
  if [ $(( $(date +%s) - started )) -gt "$timeout" ]; then
    mt_log "timeout after ${timeout}s - killing the terminal"
    wineserver -k; status=4; break
  fi
  if [ "$dismiss" = 1 ] && [ $(( $(date +%s) - started )) -gt 8 ]; then
    if test_started; then dismiss=0; else xdotool key Escape 2>/dev/null; fi
  fi
  sleep 3
done
wait "$wine_pid" 2>/dev/null
timeout 60 wineserver -w 2>/dev/null
mt_log "terminal finished after $(( $(date +%s) - started ))s"

# --- collect ------------------------------------------------------------------
now_journal=$(ls -t "$journal_dir"/*.log 2>/dev/null | head -n1)
if [ -n "$now_journal" ]; then
  skip=0
  [ "$now_journal" = "$journal" ] && skip=$journal_lines
  mt_cat_log "$now_journal" | tail -n +$((skip + 1)) >"$out/$name.log"
fi
report=$(ls "$data/reports/$name".htm* 2>/dev/null | head -n1)
if [ -z "$report" ]; then
  echo "no report produced - tester journal tail:" >&2
  tail -n 25 "$out/$name.log" >&2 2>/dev/null
  [ "$status" = 0 ] && status=1
  exit "$status"
fi
for f in "$data/reports/$name".*; do mv -f "$f" "$out/"; done
grep -E 'TestGenerator|unmatched|mismatch|no history|not enough|error' "$out/$name.log" 2>/dev/null | head -n 5 | sed 's/^/journal: /' >&2
if [ "$json" = 1 ]; then
  python3 -I "$MT_SCRIPT_DIR/mt_report.py" "$out/$name.htm" --json "$out/$name.json" --quiet && cat "$out/$name.json"
else
  python3 -I "$MT_SCRIPT_DIR/mt_report.py" "$out/$name.htm" --json "$out/$name.json"
  echo "report: $out/$name.htm"
fi
bars=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("bars") or 0)' "$out/$name.json" 2>/dev/null)
if [ "${bars:-0}" = 0 ]; then
  echo "error: the tester found no history for $symbol $period in $from..$to - import it (Scripts/wine/mt_history.py) or log in" >&2
  exit 5
fi
