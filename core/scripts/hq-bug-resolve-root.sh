#!/usr/bin/env bash
# Resolve the HQ root and allocate a private body file for /hq-bug.
#
# Usage: bash core/scripts/hq-bug-resolve-root.sh
#
# Prints SUBMIT_PATH=... and BODY_PATH=... on stdout. Exits 1 with no body
# file when the HQ root cannot be found. Works on bash 3.2. The skill calls
# this with a literal script path so the scope hook never sees a variable
# core.yaml operand.
set -u

hq_ok() {
  [ -n "$1" ] && [ -f "$1/core/core.yaml" ] && [ -f "$1/core/scripts/hq-bug-submit.sh" ]
}

HQ_DIR=""

cand="${HQ_ROOT:-}"
if hq_ok "$cand"; then
  HQ_DIR="$cand"
fi

if [ -z "$HQ_DIR" ] && [ -f "$HOME/.hq/root" ]; then
  p=$(head -n 1 "$HOME/.hq/root" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  case "$p" in
    /*|[A-Za-z]:/*)
      if hq_ok "$p"; then
        HQ_DIR="$p"
      fi
      ;;
  esac
fi

if [ -z "$HQ_DIR" ]; then
  d=$(pwd)
  while [ -n "$d" ] && [ "$d" != "/" ]; do
    if hq_ok "$d"; then
      HQ_DIR="$d"
      break
    fi
    d=$(dirname "$d")
  done
fi

if [ -z "$HQ_DIR" ]; then
  here=$(cd "$(dirname "$0")/../.." && pwd)
  if hq_ok "$here"; then
    HQ_DIR="$here"
  fi
fi

if [ -z "$HQ_DIR" ]; then
  echo "hq-bug: cannot find core/scripts/hq-bug-submit.sh under the HQ root (set HQ_ROOT or run from inside HQ)" >&2
  exit 1
fi

SUBMIT_PATH="$HQ_DIR/core/scripts/hq-bug-submit.sh"
umask 077
BODY_PATH=$(mktemp -t hq-feedback-body.XXXXXX) || { echo "mktemp failed" >&2; exit 1; }
if command -v cygpath >/dev/null 2>&1; then
  BODY_PATH=$(cygpath -m -- "$BODY_PATH") || { echo "cygpath failed" >&2; exit 1; }
fi
printf 'SUBMIT_PATH=%s\nBODY_PATH=%s\n' "$SUBMIT_PATH" "$BODY_PATH"
