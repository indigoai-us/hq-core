#!/usr/bin/env bash
# Smoke tests for context-threshold checkpoint hooks.
#
# context-warning-50.sh is RETIRED (2026-09-07): Stop-hook stdout never reaches
# the model, and its transcript-size threshold was uncalibrated. These tests
# verify the retired script stays absent from both the checkout and dispatch.

set -euo pipefail

ROOT="$(git rev-parse --show-toplevel)"
CONTEXT_HOOK="$ROOT/.claude/hooks/context-warning-50.sh"
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_contains() {
  local value="$1" needle="$2" label="$3"
  if [[ "$value" != *"$needle"* ]]; then
    fail "$label: expected to find '$needle' in output: $value"
  fi
}

[[ ! -e "$CONTEXT_HOOK" && ! -L "$CONTEXT_HOOK" ]] \
  || fail "retired context-warning-50.sh is still present"
if grep -q 'context-warning-50' "$ROOT/.claude/hooks/hook-registry.json"; then
  fail "context-warning-50 is still registered in hook-registry.json"
fi
if grep -q 'context-warning-50' "$ROOT/.claude/settings.json"; then
  fail "context-warning-50 is still registered in .claude/settings.json"
fi
if grep -q 'context-warning-50' "$ROOT/.claude/hooks/hook-gate.sh"; then
  fail "context-warning-50 is still allowlisted in hook-gate.sh"
fi

# The PreCompact checkpoint directive and the compaction-history writer are native
# hq-hook ports since US-062 (auto-checkpoint-precompact, precompact-thrashing-detector);
# their tests live in hq-cli.

echo "context checkpoint hooks smoke: ok"
