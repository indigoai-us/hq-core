#!/usr/bin/env bash
# FORWARDER — hq core deploy-reuse-check. The implementation ships in hq-cli
# 5.345.312 and later. Arguments, stdin, stdout, stderr and the exit code pass through.
# Find existing deploy records before a deploy.
set -euo pipefail
FORWARDER_PATH="${BASH_SOURCE[0]}"
FORWARDER_DIR="${FORWARDER_PATH%/*}"
[ "$FORWARDER_DIR" != "$FORWARDER_PATH" ] || FORWARDER_DIR=.
SCRIPT_DIR="$(cd "$FORWARDER_DIR" && pwd)"
FLOOR="$SCRIPT_DIR/../../../../core/scripts/lib/hq-cli-floor.sh"
if [ ! -f "$FLOOR" ]; then
  printf '%s: required library is missing: %s\n' 'deploy-reuse-check.sh' "$FLOOR" >&2
  exit 1
fi
# shellcheck source=../../../../core/scripts/lib/hq-cli-floor.sh
. "$FLOOR"
hq_cli_floor_check deploy-reuse-check.sh 5.345.312
exec hq core deploy-reuse-check "$@"
