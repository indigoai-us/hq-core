#!/usr/bin/env bash
# FORWARDER — hq deploy og-inject. The implementation ships in hq-cli 5.345.311
# and later. Arguments, stdout, stderr and the exit code pass through.
#
#   og-inject.sh <output-dir> [base-url] [app-name] [api-base]
#
# Prints one JSON line:
#   {"injected":N,"rewritten":N,"videoAdded":N,
#    "image":"card|generated|existing|none","video":"api|existing|none",
#    "changed":bool}
set -euo pipefail
FORWARDER_PATH="${BASH_SOURCE[0]}"
FORWARDER_DIR="${FORWARDER_PATH%/*}"
[ "$FORWARDER_DIR" != "$FORWARDER_PATH" ] || FORWARDER_DIR=.
SCRIPT_DIR="$(cd "$FORWARDER_DIR" && pwd)"
FLOOR="$SCRIPT_DIR/../../../../core/scripts/lib/hq-cli-floor.sh"
if [ ! -f "$FLOOR" ]; then
  printf '%s: required library is missing: %s\n' 'og-inject.sh' "$FLOOR" >&2
  exit 1
fi
# shellcheck source=../../../../core/scripts/lib/hq-cli-floor.sh
. "$FLOOR"
hq_cli_floor_check og-inject.sh 5.345.311
exec hq deploy og-inject "$@"
