#!/usr/bin/env bash
# FORWARDER — hq core worktree. The implementation ships in hq-cli 5.345.311
# and later. Arguments, stdin, stdout, stderr and the exit code pass through.
#
# Usage:
#   worktree.sh --name <slug> [--source <repo-path>] [--branch <new-branch>]
#               [--base <branch-or-ref>] [--no-pull]
set -euo pipefail
FORWARDER_PATH="${BASH_SOURCE[0]}"
FORWARDER_DIR="${FORWARDER_PATH%/*}"
[ "$FORWARDER_DIR" != "$FORWARDER_PATH" ] || FORWARDER_DIR=.
SCRIPT_DIR="$(cd "$FORWARDER_DIR" && pwd)"
HQ_ROOT="${HQ_HOME:-$(cd "$SCRIPT_DIR/../../.." && pwd)}"
FLOOR="$SCRIPT_DIR/../../../core/scripts/lib/hq-cli-floor.sh"
if [ ! -f "$FLOOR" ]; then
  printf '%s: required library is missing: %s\n' 'worktree.sh' "$FLOOR" >&2
  exit 1
fi
# shellcheck source=../../../core/scripts/lib/hq-cli-floor.sh
. "$FLOOR"
hq_cli_floor_check worktree.sh 5.345.311
args=("$@")
if command -v cygpath >/dev/null 2>&1; then
  HQ_ROOT="$(cygpath -m "$HQ_ROOT")"
  # Absolute --source values become Windows paths, as lib/forwarder.sh does.
  for ((i = 0; i < ${#args[@]}; i++)); do
    case "${args[i]}" in
      --source)
        if (( i + 1 < ${#args[@]} )); then
          case "${args[i + 1]}" in /*) args[i + 1]="$(cygpath -m "${args[i + 1]}")" ;; esac
          i=$((i + 1))
        fi
        ;;
      --source=/*) args[i]="--source=$(cygpath -m "${args[i]#--source=}")" ;;
    esac
  done
fi
MSYS2_ARG_CONV_EXCL='*' exec hq core --hq-root "$HQ_ROOT" worktree ${args[@]+"${args[@]}"}
