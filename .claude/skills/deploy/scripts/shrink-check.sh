#!/usr/bin/env bash
# FORWARDER — hq deploy shrink-check. The implementation ships in hq-cli
# 5.345.311 and later. Arguments, stdout, stderr and the exit code pass through.
#
#   shrink-check.sh --new-dir <dir> (--live-dir <dir> | --live-index-file <file>)
#                   [--confirm-shrink]
#
# Prints one JSON line. Exit 0 when nothing shrank or --confirm-shrink was
# given, 3 when a shrink is unconfirmed, 64 on bad arguments.
set -euo pipefail
FORWARDER_PATH="${BASH_SOURCE[0]}"
FORWARDER_DIR="${FORWARDER_PATH%/*}"
[ "$FORWARDER_DIR" != "$FORWARDER_PATH" ] || FORWARDER_DIR=.
SCRIPT_DIR="$(cd "$FORWARDER_DIR" && pwd)"
FLOOR="$SCRIPT_DIR/../../../../core/scripts/lib/hq-cli-floor.sh"
if [ ! -f "$FLOOR" ]; then
  printf '%s: required library is missing: %s\n' 'shrink-check.sh' "$FLOOR" >&2
  exit 1
fi
# shellcheck source=../../../../core/scripts/lib/hq-cli-floor.sh
. "$FLOOR"
hq_cli_floor_check shrink-check.sh 5.345.311
exec hq deploy shrink-check "$@"
