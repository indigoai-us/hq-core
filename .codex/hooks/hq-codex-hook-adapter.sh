#!/bin/bash
# One-release forwarder for configurations already loaded by codex.
export BASH_ENV=/dev/null
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd -P)"
if [ -z "$root" ] || [ ! -r "$root/core/scripts/lib/legacy-hook-forwarder.sh" ]; then
  printf 'HQ codex hook: cannot locate the compatibility forwarder\n' >&2
  exit 2
fi
exec /bin/bash "$root/core/scripts/lib/legacy-hook-forwarder.sh" codex "$root"
