#!/usr/bin/env bash
set -euo pipefail

ROOT="${1:-.}"
REQUIRED=(
  ".claude/hooks/hook-gate.sh"
)

if [ ! -d "$ROOT" ]; then
  printf '::error::release tree %s is not a directory\n' "$ROOT" >&2
  exit 2
fi

failed=0
problem() {
  printf '::error::release tree %s: %s. Deployed agents-v2 hook adapters refuse every tool call without this file.\n' "$1" "$2" >&2
  failed=1
}

for rel in "${REQUIRED[@]}"; do
  path="$ROOT/$rel"
  if [ -L "$path" ]; then
    problem "$rel" "is a symlink, not a regular file"
  elif [ ! -f "$path" ]; then
    problem "$rel" "is missing"
  elif [ ! -s "$path" ]; then
    problem "$rel" "is empty"
  elif [ ! -x "$path" ]; then
    problem "$rel" "is not executable"
  elif [ "$(head -c 2 "$path")" != '#!' ]; then
    problem "$rel" "does not start with a shebang"
  else
    printf 'ok - %s\n' "$rel"
  fi
done

exit "$failed"
