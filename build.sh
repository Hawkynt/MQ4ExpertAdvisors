#!/usr/bin/env bash
# Compiles every .mq4/.mq5 in Experts/ (or the given files/folders) with the
# Wine-hosted MetaEditor. See Scripts/wine/README.md.
cd "$(dirname "$0")" || exit 2
[ $# -gt 0 ] || set -- Experts
exec Scripts/wine/mql-compile.sh -q "$@"
