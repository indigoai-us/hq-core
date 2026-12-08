#!/usr/bin/env bash
# Hermetic release contract for Claude, Codex, Grok, Cowork, and Antigravity surfaces.
set -euo pipefail

ROOT="$(git rev-parse --show-toplevel)"
VALIDATOR="$ROOT/core/scripts/validate-agent-runtime-contracts.mjs"
HOOK_LIB="$ROOT/core/scripts/hook-lib.sh"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

run() {
  echo "=== $1 ==="
  shift
  "$@"
}

[ -n "${HQ_AGENT_RUNTIME_PARSER_ROOT:-}" ] \
  || fail "HQ_AGENT_RUNTIME_PARSER_ROOT is required; run the validator install-parser command documented in cross-platform-support.md"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

run "Cowork + Claude/Codex skill discovery" node "$VALIDATOR"
[ -f "$ROOT/core/packages/hq-pack-cowork/skills/hq-cowork-search/SKILL.md" ] \
  || fail "hq-cowork-search is missing from the shipped Cowork surface"
[ -f "$ROOT/core/packages/hq-pack-cowork/skills/hq-cowork-secrets/SKILL.md" ] \
  || fail "hq-cowork-secrets is missing from the shipped Cowork surface"

run "valid and malformed metadata fixtures" \
  bash "$ROOT/core/scripts/tests/agent-runtime-skill-metadata.test.sh"
run "complete and missing permission fixtures" \
  bash "$ROOT/core/scripts/tests/agent-runtime-permissions.test.sh"
run "Claude executable-bit fallback" \
  bash "$ROOT/core/scripts/tests/hook-gate-exec-bit.test.sh"
run "Codex/Grok advisory and blocking protocols" \
  bash "$ROOT/core/scripts/tests/hook-runtime-diagnostics.test.sh"
run "bounded-action scope contract (Claude+Codex shared text)" \
  bash "$ROOT/core/scripts/tests/startwork-bounded-action-contract.test.sh"

. "$HOOK_LIB"
FIX_ROOT="$TMP/hq"
mkdir -p "$FIX_ROOT/workspace"
payload='{"session_id":"runtime-e2e","tool_input":{"command":"token-must-not-leak"}}'
missing="$FIX_ROOT/.claude/hooks/missing.sh"

set +e
hq_launch_shell_path "$FIX_ROOT" "$missing" "$payload" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 127 ] || fail "missing hook should return launch status 127, got $rc"
warning="$(hq_hook_launch_warning_text \
  "$payload" "$FIX_ROOT" "advisory" "hook" "missing" "$missing" "$HQ_HOOK_LAST_CAUSE")"
[ -n "$warning" ] || fail "missing hook must produce visible remediation"
printf '%s' "$warning" | grep >/dev/null -F 'chmod u+x "$HQ_ROOT/.claude/hooks/missing.sh"' \
  || fail "missing hook remediation must contain the exact safe chmod command"
if printf '%s' "$warning" | grep >/dev/null -F 'token-must-not-leak'; then
  fail "hook payload leaked into remediation"
fi

if grep -Eq '\[ -x "\$script" \] \|\| return 0' \
  "$ROOT/core/scripts/tests/fixtures/us027-retired/.codex/hooks/hq-codex-hook-adapter.sh" \
  "$ROOT/core/scripts/tests/fixtures/us027-retired/.grok/hooks/hq-grok-hook-adapter.sh"; then
  fail "runtime adapter still silently skips a non-executable hook before recovery"
fi

grep -Fq 'node core/scripts/validate-agent-runtime-contracts.mjs' \
  "$ROOT/core/knowledge/public/hq-core/cross-platform-support.md" \
  || fail "cross-platform docs must include the local validation command"

assert_err_contains() {
  local file="$1"
  local needle="$2"
  if ! grep -Fq "$needle" "$file"; then
    echo "--- $file ---" >&2
    cat "$file" >&2 || true
    fail "expected validator stderr to contain: $needle"
  fi
}

setup_hermetic_core_fixture() {
  local dir="$1"
  mkdir -p "$dir/.claude/skills" "$dir/.agents/rules" "$dir/core/settings" "$dir/core/docs/hq"
  cp "$ROOT/core/settings/runtime-builtin-collisions.json" "$dir/core/settings/runtime-builtin-collisions.json"
  cp "$ROOT/.agents/rules/hq.md" "$dir/.agents/rules/hq.md"
  cp "$ROOT/core/docs/hq/HARNESS-HOOK-COVERAGE.md" "$dir/core/docs/hq/HARNESS-HOOK-COVERAGE.md"
}

echo "=== Antigravity surface contract (hermetic fixture + negative paths) ==="
AG_OK="$TMP/ag-ok"
setup_hermetic_core_fixture "$AG_OK"
mkdir -p "$AG_OK/.claude/skills/sample-ok"
cat > "$AG_OK/.claude/skills/sample-ok/SKILL.md" <<'EOF'
---
name: sample-ok
description: "Hermetic Antigravity-compatible skill fixture."
allowed-tools: Read
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# sample-ok
EOF
node "$VALIDATOR" --root "$AG_OK" >"$TMP/ag-ok.out" 2>"$TMP/ag-ok.err" \
  || fail "hermetic 5-surface fixture should pass: $(cat "$TMP/ag-ok.err")"
assert_err_contains "$TMP/ag-ok.out" "antigravity: .agents/rules/hq.md + HARNESS-HOOK-COVERAGE.md verified"

# Negative path 1: duplicate workspace .agents/hooks.json violates Antigravity single-surface rule
AG_DUP="$TMP/ag-dup-hooks"
setup_hermetic_core_fixture "$AG_DUP"
printf '{"hooks":{}}\n' > "$AG_DUP/.agents/hooks.json"
if node "$VALIDATOR" --root "$AG_DUP" >"$TMP/ag-dup.out" 2>"$TMP/ag-dup.err"; then
  fail "duplicate workspace .agents/hooks.json must fail Antigravity surface validation"
fi
assert_err_contains "$TMP/ag-dup.err" ".agents/hooks.json"
assert_err_contains "$TMP/ag-dup.err" "rule: antigravity-surface-contract"
assert_err_contains "$TMP/ag-dup.err" "remediation:"

# Negative path 2: description > 200 chars (250-char fixture)
NEG_DESC="$TMP/neg-desc-250"
setup_hermetic_core_fixture "$NEG_DESC"
mkdir -p "$NEG_DESC/.claude/skills/too-long"
LONG_DESC="$(printf 'a%.0s' {1..250})"
cat > "$NEG_DESC/.claude/skills/too-long/SKILL.md" <<EOF
---
name: too-long
description: "$LONG_DESC"
allowed-tools: Read
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# too-long
EOF
if node "$VALIDATOR" --root "$NEG_DESC" >"$TMP/neg-desc.out" 2>"$TMP/neg-desc.err"; then
  fail "250-char description must fail validation"
fi
assert_err_contains "$TMP/neg-desc.err" ".claude/skills/too-long/SKILL.md"
assert_err_contains "$TMP/neg-desc.err" "rule: description-max-length"
assert_err_contains "$TMP/neg-desc.err" "remediation:"

# Negative path 3: undeclared Antigravity built-in slash collision (/learn)
NEG_COLLISION="$TMP/neg-collision"
setup_hermetic_core_fixture "$NEG_COLLISION"
mkdir -p "$NEG_COLLISION/.claude/skills/learn"
cat > "$NEG_COLLISION/.claude/skills/learn/SKILL.md" <<'EOF'
---
name: learn
description: "Skill colliding with Antigravity built-in /learn without declaring hq_collisions."
allowed-tools: Read
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# learn
EOF
if node "$VALIDATOR" --root "$NEG_COLLISION" >"$TMP/neg-coll.out" 2>"$TMP/neg-coll.err"; then
  fail "undeclared Antigravity built-in slash collision must fail validation"
fi
assert_err_contains "$TMP/neg-coll.err" ".claude/skills/learn/SKILL.md"
assert_err_contains "$TMP/neg-coll.err" "rule: builtin-slash-collision"
assert_err_contains "$TMP/neg-coll.err" "antigravity:learn"
assert_err_contains "$TMP/neg-coll.err" "remediation:"

# Negative path 4: blocked Codex $VAR/ path operand in literal bash block
NEG_CODEX="$TMP/neg-codex-var"
setup_hermetic_core_fixture "$NEG_CODEX"
mkdir -p "$NEG_CODEX/.claude/skills/cleanup"
cat > "$NEG_CODEX/.claude/skills/cleanup/SKILL.md" <<'EOF'
---
name: cleanup
description: "Fixture with blocked Codex shell variable path operand."
allowed-tools: Bash
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# cleanup

```bash
bash "$HQ_ROOT/core/scripts/rebuild-all-indexes.sh"
```
EOF
if node "$VALIDATOR" --root "$NEG_CODEX" >"$TMP/neg-codex.out" 2>"$TMP/neg-codex.err"; then
  fail "blocked Codex \$VAR/ path operand must fail validation"
fi
assert_err_contains "$TMP/neg-codex.err" ".claude/skills/cleanup/SKILL.md"
assert_err_contains "$TMP/neg-codex.err" "rule: codex-blocked-var-path-operand"
assert_err_contains "$TMP/neg-codex.err" "remediation:"

echo "ALL PASS: agent-runtime-contracts-e2e (Claude, Codex, Grok, Cowork, Antigravity)"
