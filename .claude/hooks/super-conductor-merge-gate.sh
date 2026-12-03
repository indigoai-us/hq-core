#!/usr/bin/env bash
# A merge from a /super-conductor session (the conductor or a lane on its
# link) needs an answered decision row for that repo, PR and head, or a
# company standing merge order with a clean review and green checks. The
# logic is core/scripts/super-conductor-merge-gate.mjs; sessions on no link,
# or on a link with no decision queue, are not gated. With no node the hook
# allows, like the other PreToolUse shims. When the gate exits non-zero or
# crashes on a command that mentions gh and merge, the shim refuses.
set -uo pipefail
command -v node >/dev/null 2>&1 || exit 0
root="${CLAUDE_PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)}"
script="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)/core/scripts/super-conductor-merge-gate.mjs"
[ -f "$script" ] || exit 0
input="$(cat)"
out="$(printf '%s' "$input" | node "$script" hook "$root" 2>/dev/null)"
rc=$?
if [ "$rc" -ne 0 ]; then
  if printf '%s' "$input" | grep -q 'gh' && printf '%s' "$input" | grep -qi 'merge'; then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"super-conductor merge gate: the gate failed on a merge command; refusing."}}'
  fi
  exit 0
fi
[ -n "$out" ] && printf '%s\n' "$out"
exit 0
