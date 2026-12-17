#!/usr/bin/env bash
# setup-facts.sh: everything /setup needs to know before it says a word, as one
# JSON object. Read-only and always exits 0.
#
# Usage: bash core/scripts/setup-facts.sh               what is true; only counts past sessions
#        bash core/scripts/setup-facts.sh --past-work   how their recent AI sessions began and
#                                                       ended, redacted; only after they said yes
#
# WHY: /setup used to find these out with about twenty separate commands. In
# the Claude and Codex apps the person watched every one of them, including the
# ones HQ's own safety rules refused, before they were asked anything.

set -u

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# The desktop app installs HQ's tools here. An AI app opened from the Dock does
# not load the shell profile that puts them on PATH.
support="${HOME}/Library/Application Support/Indigo HQ/toolchain"
for dir in \
  "${HOME}/.local/bin" \
  "${support}/git-shim" \
  "${support}/npm-global/bin" \
  "${support}/node/bin" \
  "${HOME}/.hq/bin"; do
  [ -d "${dir}" ] && PATH="${dir}:${PATH}"
done
if [ -n "${LOCALAPPDATA:-}" ] && command -v cygpath >/dev/null 2>&1; then
  for dir in node npm-prefix npm-global/bin; do
    win="$(cygpath -u -- "${LOCALAPPDATA}")/IndigoHQ/toolchain/${dir}"
    [ -d "${win}" ] && PATH="${win}:${PATH}"
  done
fi
export PATH

if ! command -v node >/dev/null 2>&1; then
  printf '{"missingTools":["node"]}\n'
  exit 0
fi
if [ "${1:-}" = "--past-work" ]; then
  node "${root}/core/scripts/setup-past-work.mjs" "${root}" ||
    printf 'Could not read past work. Carry on without it.\n'
  exit 0
fi
node "${root}/core/scripts/setup-facts.mjs" "${root}" || printf '{"error":"facts unavailable"}\n'
exit 0
