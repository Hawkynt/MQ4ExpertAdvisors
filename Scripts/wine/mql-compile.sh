#!/usr/bin/env bash
# Compiles MQL4/MQL5 sources with the Wine-hosted MetaEditor.
#
#   mql-compile.sh [--mt 4|5] [--inc MQLDIR] [--log FILE] [-q] SOURCE|DIR...
#
# SOURCE is a .mq4/.mq5 file; a DIR compiles every .mq4/.mq5 below it.
# The version follows the extension (.mq4 -> MT4, .mq5 -> MT5) unless --mt is
# given. Relative #include "..." resolve from the source's own folder;
# #include <...> resolves from the terminal's MQL4/MQL5 folder, or from MQLDIR
# (the folder that contains Include/) with --inc. The binary lands next to the
# source. The compiler log is printed (only errors/warnings/result with -q) and
# also written to FILE with --log (appended for several sources).
# Exit: 0 all compiled, 1 compile errors, 2 usage/setup problem.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/mt-common.sh"

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

force_mt= inc= logcopy= quiet=0 sources=()
while [ $# -gt 0 ]; do
  case $1 in
    --mt) force_mt=$2; shift 2 ;;
    --inc) inc=$2; shift 2 ;;
    --log) logcopy=$2; shift 2 ;;
    -q|--quiet) quiet=1; shift ;;
    -h|--help) usage ;;
    -*) mt_die "unknown option $1" ;;
    *) sources+=("$1"); shift ;;
  esac
done
[ ${#sources[@]} -gt 0 ] || usage

files=()
for s in "${sources[@]}"; do
  if [ -d "$s" ]; then
    while IFS= read -r -d '' f; do files+=("$f"); done < <(find "$s" -type f \( -iname '*.mq4' -o -iname '*.mq5' \) -print0 | sort -z)
  elif [ -f "$s" ]; then
    files+=("$s")
  else
    mt_die "not found: $s"
  fi
done
[ ${#files[@]} -gt 0 ] || mt_die "no .mq4/.mq5 sources in: ${sources[*]}"
[ -n "$logcopy" ] && : >"$logcopy"

# project root = git top level of the source (so "../Libraries" style includes stay inside the alias)
project_root() {
  local d
  d=$(git -C "$(dirname "$1")" rev-parse --show-toplevel 2>/dev/null) || d=$(dirname "$1")
  realpath "$d"
}

failed=0 compiled=0 current_mt=
trap 'mt_display_stop' EXIT
for f in "${files[@]}"; do
  f=$(realpath "$f")
  ext=${f##*.}; ext=${ext,,}
  mt=$force_mt
  [ -z "$mt" ] && case $ext in mq4) mt=4 ;; mq5) mt=5 ;; *) mt_die "$f: use --mt for .$ext" ;; esac
  if [ "$mt" != "$current_mt" ]; then
    mt_select "$mt"; current_mt=$mt
    [ -n "$MT_EDITOR" ] || mt_die "no metaeditor in $MT_DIR"
    [ -n "${DISPLAY_STARTED:-}" ] || { mt_display_start; DISPLAY_STARTED=1; }
  fi
  root=$(project_root "$f")
  rel=${f#"$root"/} shown=${f#"$root"/}
  # spaces in sub-folders: alias the source's own folder instead of the project root
  case $(dirname "$rel") in *' '*) root=$(dirname "$f"); rel=$(basename "$f") ;; esac
  # spaces in the file name: compile through a space-free sibling symlink
  name=$(basename "$f") cname=$name tmplink=
  if [[ $name == *' '* ]]; then
    cname=".mqlc_${name// /_}"; tmplink="$(dirname "$f")/$cname"
    ln -sfn "$name" "$tmplink"; rel="$(dirname "$rel")/$cname"; rel=${rel#./}
  fi
  src_win="$(mt_alias_dir "$root")\\${rel//\//\\}"
  logdir="$WINEPREFIX/drive_c/mqlsrc/.logs"; mkdir -p "$logdir"
  log="$logdir/$cname.log"; rm -f "$log"
  bin="${f%.*}.ex${mt}" cbin="$(dirname "$f")/${cname%.*}.ex${mt}"
  before=$(stat -c %Y "$bin" 2>/dev/null || echo 0)
  args=(/portable "/compile:$src_win" "/log:C:\\mqlsrc\\.logs\\$cname.log")
  [ -n "$inc" ] && args+=("/inc:$(mt_alias_dir "$inc")")
  (mt_lock 600; cd "$MT_DIR" && timeout 300 wine "$MT_EDITOR" "${args[@]}" >/dev/null 2>&1)
  if [ -n "$tmplink" ]; then
    rm -f "$tmplink"
    [ -f "$cbin" ] && mv -f "$cbin" "$bin"
  fi
  if [ ! -s "$log" ]; then
    echo "$shown: no compiler log produced (MetaEditor did not run?)" >&2
    failed=$((failed + 1)); continue
  fi
  text=$(mt_cat_log "$log" | sed "s|\\\\|/|g; s|C:/mqlsrc/[^/]*/|$root/|g; s|C:/|$WINEPREFIX/drive_c/|g" | grep -v 'generating code [0-9]')
  [ -n "$tmplink" ] && text=${text//"$cname"/"$name"}
  [ -n "$logcopy" ] && printf '%s\n' "$text" >>"$logcopy"
  if [ "$quiet" = 1 ]; then
    printf '%s\n' "$text" | grep -E ' (error|warning) [0-9]+:|^Result:' | sed "s|^Result:|$shown: Result:|"
  else
    printf '%s\n' "$text" | grep -v '^$'
  fi
  result=$(printf '%s\n' "$text" | grep -Eo 'Result: [0-9]+ errors?' | grep -Eo '[0-9]+')
  after=$(stat -c %Y "$bin" 2>/dev/null || echo 0)
  if [ -z "$result" ] || [ "$result" -gt 0 ] || [ "$after" -lt "$before" ] || [ ! -f "$bin" ]; then
    failed=$((failed + 1))
  else
    compiled=$((compiled + 1))
  fi
done
echo "compiled: $compiled, failed: $failed" >&2
[ "$failed" -eq 0 ] || exit 1
