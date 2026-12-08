#!/usr/bin/env bash
set -euo pipefail

# Targeted 127 and absent-helper behavior for simple registered hook callers.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
OUT="$TMP/out"; ERR="$TMP/err"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf '  ok: %s\n' "$*"; }

make_root() {
  local name="$1" root
  root="$TMP/$name"
  mkdir -p "$root/.claude/hooks" "$root/.claude/state" "$root/core/scripts" \
    "$root/core/scripts/lib"
  printf '%s' "$root"
}

make_forwarder_stub() {
  local helper_path="$1" helper_name="$2" call_log="$3"
  mkdir -p "$(dirname "$helper_path")"
  cat > "$helper_path" <<EOF
#!/usr/bin/env bash
printf '%s\\n' '$helper_name: this script needs hq-cli >= 5.78.0 (found 5.77.0); upgrade with: npm install -g @indigoai-us/hq-cli@latest' >&2
printf 'called\\n' >> '$call_log'
exit 127
EOF
  chmod +x "$helper_path"
}

run_hook() {
  local root="$1" hook="$2" payload="${3:-}" rc
  if printf '%s' "$payload" | env -u HQ_ROOT -u HQ_POLICY_WORKER_DIR CLAUDE_PROJECT_DIR="$root" \
    bash "$hook" >"$OUT" 2>"$ERR"; then
    rc=0
  else
    rc=$?
  fi
  printf '%s' "$rc"
}

assert_empty_result() {
  local label="$1" rc="$2"
  [ "$rc" = 0 ] && [ ! -s "$OUT" ] && [ ! -s "$ERR" ] \
    || fail "$label expected exit 0 with empty stdout/stderr (rc=$rc stdout=$(cat "$OUT") stderr=$(cat "$ERR"))"
}

JOURNAL_BANNER="$TMP/journal-banner.expected"
cat > "$JOURNAL_BANNER" <<'EOF'
╔══════════════════════════════════════════════════════════════╗
║  Autocompact about to run — JOURNAL ENTRY RECOMMENDED        ║
╠══════════════════════════════════════════════════════════════╣
║  Raw tool-results in the prefix will be lossy-compressed.    ║
║  Write a journal entry NOW capturing:                        ║
║    • Goal of the current slice of work                       ║
║    • Findings worth recovering (non-obvious things learned)  ║
║    • Decisions made (with rejected alternatives if useful)   ║
║    • What the next slice will pick up                        ║
║                                                              ║
║    /journal "<title>"                                        ║
║                                                              ║
║  Post-compact, raw tool-results are gone — the journal entry ║
║  is what survives. Read it back via /journal --read <NNN>.   ║
╚══════════════════════════════════════════════════════════════╝
EOF

# journal-precompact: helper exit 127 and helper absence both retain the exact
# static reminder; only a present stub is invoked.
# journal-precompact, journal-due, native-plan-project-sync, repair-stale-review-base retired to native hq-hook (US-027).

ROOT_INJECT="$(make_root inject-policy)"
cp "$ROOT/.claude/hooks/inject-policy-on-trigger.sh" "$ROOT_INJECT/.claude/hooks/"
cp "$ROOT/core/scripts/hook-lib.sh" "$ROOT_INJECT/core/scripts/"
ln -s "$ROOT/core/scripts/eval-trigger.sh" "$ROOT_INJECT/core/scripts/eval-trigger.sh"
INJECT_HELPER="$ROOT_INJECT/core/scripts/derive-trigger-facts.sh"
ln -s "$ROOT/core/scripts/derive-trigger-facts.sh" "$INJECT_HELPER"
ln -s "$ROOT/core/scripts/lib/hq-cli-floor.sh" "$ROOT_INJECT/core/scripts/lib/hq-cli-floor.sh"
ln -s "$ROOT/core/scripts/lib/forwarder.sh" "$ROOT_INJECT/core/scripts/lib/forwarder.sh"
MOCK_CLI="$TMP/old-hq-cli"
mkdir -p "$MOCK_CLI"
cat > "$MOCK_CLI/hq" <<'EOF'
#!/usr/bin/env bash
if [ "${1-}" = "--version" ]; then printf '5.341.2\n'; exit 0; fi
printf 'unexpected old hq invocation: %s\n' "$*" >&2
exit 64
EOF
chmod +x "$MOCK_CLI/hq"
PAYLOAD='{"hook_event_name":"PostToolUse","session_id":"contract-session","tool_name":"Bash","tool_input":{"command":"echo ok"},"tool_response":{"exit_code":0}}'
rc="$(PATH="$MOCK_CLI:$PATH" run_hook "$ROOT_INJECT" "$ROOT_INJECT/.claude/hooks/inject-policy-on-trigger.sh" "$PAYLOAD")"
[ "$rc" = 0 ] && [ ! -s "$OUT" ] || fail "inject derive 127 changed status/stdout"
printf '%s\n' 'derive-trigger-facts.sh: this script needs hq-cli >= 5.342.5 (found 5.341.2); upgrade with: npm install -g @indigoai-us/hq-cli@latest' > "$TMP/inject.expected"
cmp -s "$TMP/inject.expected" "$ERR" || fail "inject derive 127 stderr differs: $(cat "$ERR")"
rm -f "$INJECT_HELPER"
rc="$(run_hook "$ROOT_INJECT" "$ROOT_INJECT/.claude/hooks/inject-policy-on-trigger.sh" "$PAYLOAD")"
assert_empty_result "inject derive absent" "$rc"
pass "inject-policy-on-trigger ignores derive 127 and remains silent when absent"

# eval-trigger is only a file-presence gate here. A forwarder-shaped file is
# not executed; absence suppresses frontmatter evaluation. With no policies,
# both paths have identical byte output and exit status.
ROOT_EVAL="$(make_root inject-eval-guard)"
cp "$ROOT/.claude/hooks/inject-policy-on-trigger.sh" "$ROOT_EVAL/.claude/hooks/"
cp "$ROOT/core/scripts/hook-lib.sh" "$ROOT_EVAL/core/scripts/"
ln -s "$ROOT/core/scripts/derive-trigger-facts.sh" "$ROOT_EVAL/core/scripts/derive-trigger-facts.sh"
ln -s "$ROOT/core/scripts/lib/forwarder.sh" "$ROOT_EVAL/core/scripts/lib/forwarder.sh"
ln -s "$ROOT/core/scripts/lib/hq-cli-floor.sh" "$ROOT_EVAL/core/scripts/lib/hq-cli-floor.sh"
cp "$ROOT/core/scripts/lib/transcript-tail.sh" "$ROOT_EVAL/core/scripts/lib/"
cp "$ROOT/core/scripts/lib/trigger-fact-text.awk" "$ROOT_EVAL/core/scripts/lib/"
EVAL_LOG="$TMP/inject-eval.calls"
make_forwarder_stub "$ROOT_EVAL/core/scripts/eval-trigger.sh" eval-trigger.sh "$EVAL_LOG"
PAYLOAD='{"hook_event_name":"PostToolUse","session_id":"contract-session","tool_name":"Bash","tool_input":{"command":"echo ok"},"tool_response":{"exit_code":0}}'
rc="$(run_hook "$ROOT_EVAL" "$ROOT_EVAL/.claude/hooks/inject-policy-on-trigger.sh" "$PAYLOAD")"
assert_empty_result "inject eval presence guard" "$rc"
[ ! -e "$EVAL_LOG" ] || fail "inject hook executed eval-trigger despite its inline parser"
rm -f "$ROOT_EVAL/core/scripts/eval-trigger.sh"
rc="$(run_hook "$ROOT_EVAL" "$ROOT_EVAL/.claude/hooks/inject-policy-on-trigger.sh" "$PAYLOAD")"
assert_empty_result "inject eval absent" "$rc"
pass "inject eval-trigger presence guard never executes the helper"

# session-title: the actual title helper is fail-soft behind 2>/dev/null; both
# a 127 forwarder and absence produce the empty hook response.
# session-title.sh retired to native hq-hook (US-027).

echo "PASS: simple hook helper failure contracts"
