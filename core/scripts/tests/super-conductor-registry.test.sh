#!/usr/bin/env bash
# Pins Project Super-Conductor v2 skill contracts & legacy registry helpers:
#   - super-conductor-registry.mjs and super-conductor-inline-decisions.mjs
#     unit tests in throwaway directories;
#   - .claude/skills/super-conductor/SKILL.md stays <= 15 KB, harness-neutral
#     across Claude/Codex/Grok/Antigravity (zero Claude-Desktop-only refusal),
#     and documents hq conductor promote/migrate/state/drain/topology/handoff/
#     doctor, 4-runtime dispatch, inline decisions, local_decisions, and
#     co-pilot delegation.
set -uo pipefail

ROOT="${HQ_TEST_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
SKILL="$ROOT/.claude/skills/super-conductor/SKILL.md"
fail=0
check() { if [[ "$2" -ne 0 ]]; then echo "FAIL: $1" >&2; fail=1; fi; }

node --test "$ROOT/core/scripts/tests/super-conductor-registry.test.mjs" "$ROOT/core/scripts/tests/super-conductor-inline-decisions.test.mjs"
check "registry and inline decision unit tests" $?

size_bytes="$(wc -c < "$SKILL" | tr -d ' ')"
[[ "$size_bytes" -le 15360 ]]
check "skill size <= 15 KB (actual: ${size_bytes} bytes)" $?

if grep -qF -- "## Runtime guard (Claude Desktop only)" "$SKILL"; then
  check "skill must not contain Claude-Desktop-only refusal guard" 1
fi

for needle in \
  'hq_runtimes: "claude,codex,grok,antigravity"' \
  "hq conductor promote" \
  "hq conductor migrate" \
  "hq conductor state" \
  "--for-turn" \
  "hq conductor drain" \
  "hq conductor topology" \
  "hq conductor handoff" \
  "hq conductor doctor" \
  "asyncRewake" \
  "invoke_subagent" \
  "codex app-server" \
  "PreToolUse" \
  "local_decisions" \
  "co_pilot_share" \
  "authority.owner_personal"; do
  grep -qF -- "$needle" "$SKILL"
  check "skill mentions: $needle" $?
done

if [[ "$fail" -ne 0 ]]; then exit 1; fi
echo "ok: super-conductor-registry (skill=${size_bytes} bytes, 4-runtime v2)"
