#!/usr/bin/env bash
# Back-tests one expert: ./test.sh NAME|PATH [mt-backtest.sh options]
# NAME resolves to Experts/NAME.mq4 (or .mq5). See Scripts/wine/README.md.
cd "$(dirname "$0")" || exit 2
[ $# -gt 0 ] || { echo "usage: $0 EXPERT [options]  (options: Scripts/wine/mt-backtest.sh --help)" >&2; exit 2; }
expert=$1; shift
for candidate in "$expert" "Experts/$expert.mq4" "Experts/$expert.mq5"; do
  [ -f "$candidate" ] && { expert=$candidate; break; }
done
exec Scripts/wine/mt-backtest.sh --expert "$expert" "$@"
