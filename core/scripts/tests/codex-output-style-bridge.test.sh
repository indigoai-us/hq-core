#!/usr/bin/env bash
# Regression coverage for the Codex output-style bridge.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_link_target() {
  local link_path="$1"
  local expected="$2"
  [[ -L "${link_path}" ]] || fail "${link_path} is not a symlink"
  local actual
  actual="$(readlink "${link_path}")"
  [[ "${actual}" == "${expected}" ]] || fail "${link_path}: expected '${expected}', got '${actual}'"
}

command -v hq >/dev/null 2>&1 || fail "hq CLI not on PATH"

HQ_ROOT="${TMP}/HQ"
mkdir -p \
  "${HQ_ROOT}/.claude/commands" \
  "${HQ_ROOT}/.claude/hooks" \
  "${HQ_ROOT}/.claude/policies" \
  "${HQ_ROOT}/.claude/skills/demo/agents" \
  "${HQ_ROOT}/.claude/output-styles"

cat > "${HQ_ROOT}/.claude/settings.json" <<'JSON'
{
  "outputStyle": "HQ"
}
JSON

cat > "${HQ_ROOT}/.claude/output-styles/hq.md" <<'MD'
---
name: HQ
---

Terse chat voice.
MD

cat > "${HQ_ROOT}/.claude/commands/demo.md" <<'MD'
# /demo
MD

cat > "${HQ_ROOT}/.claude/skills/demo/SKILL.md" <<'MD'
---
name: demo
description: Demo skill.
---
MD

HOME="${TMP}/home" hq core --hq-root "${HQ_ROOT}" codex-skill-bridge install --root "${HQ_ROOT}" >"${TMP}/codex-output-style-bridge.out"

assert_link_target "${HQ_ROOT}/.codex/output-style.md" "${HQ_ROOT}/.claude/output-styles/hq.md"

status="$(HOME="${TMP}/home" hq core --hq-root "${HQ_ROOT}" codex-skill-bridge status --root "${HQ_ROOT}")"
[[ "${status}" == *"Active output style: HQ"* ]] || fail "status did not report active HQ style"
[[ "${status}" == *"Project Codex output-style bridge"* ]] || fail "status did not report output-style bridge"
[[ "${status}" == *"status: healthy"* ]] || fail "status did not report healthy bridges"

echo "codex output-style bridge tests passed"
