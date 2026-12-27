#!/usr/bin/env bash
# setup-facts.sh: everything /setup needs to know before it says a word, as one
# JSON object. Read-only and always exits 0.
#
# Usage: bash core/scripts/setup-facts.sh               what is true; only counts past sessions
#        bash core/scripts/setup-facts.sh --past-work   what stands out in every AI session here,
#                                                       redacted; only after they said yes
#        bash core/scripts/setup-facts.sh --past-work --find "words"
#                                                       the messages with those words; same rule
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
# Several AI apps keep chats in SQLite. Node 22.5 to 22.12, which HQ installs on
# Windows, has it behind a flag that older versions refuse.
sqlite=()
node --no-warnings --experimental-sqlite -e 0 >/dev/null 2>&1 && sqlite=(--no-warnings --experimental-sqlite)
# What Node says about an error can quote a file, so it is kept out of the chat.
if [ "${1:-}" = "--past-work" ]; then
  words=""
  [ "${2:-}" = "--find" ] && words="${3:-}"
  node ${sqlite[@]+"${sqlite[@]}"} "${root}/core/scripts/setup-past-work.mjs" "${root}" "${words}" 2>/dev/null ||
    printf 'Could not read past work. Carry on without it.\n'
  exit 0
fi
node ${sqlite[@]+"${sqlite[@]}"} "${root}/core/scripts/setup-facts.mjs" "${root}" 2>/dev/null || printf '{"error":"facts unavailable"}\n'
exit 0
