#!/usr/bin/env bash
# hq-core: public
# US-402 P1: hq-agent-session fail-closed entrypoint tests
# Covers: valid request, missing companySlug, symlinked HQ root, traversal slug.

set -euo pipefail

SRC_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT="$SRC_ROOT/core/scripts/hq-agent-session.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $1" >&2; exit 1; }
pass() { echo "  ok: $1"; }

# Fixture HQ root with one present company
FIXTURE="$TMP/hq"
mkdir -p "$FIXTURE/core" "$FIXTURE/companies/indigo/settings" \
  "$FIXTURE/workspace/sessions" "$FIXTURE/.claude/hooks" \
  "$FIXTURE/core/knowledge/public/hq-core" \
  "$FIXTURE/core/scripts"
# core.yaml + schemas + scripts linked from real tree
cp "$SRC_ROOT/core/core.yaml" "$FIXTURE/core/core.yaml"
mkdir -p "$FIXTURE/core/schemas"
cp "$SRC_ROOT/core/schemas/"*.json "$FIXTURE/core/schemas/"
# Point script deps at real lib/ + hooks (absolute via env HQ_AGENT_WORKDIR for root only)
# We copy/symlink the scripts the entrypoint needs.
cp "$SCRIPT" "$FIXTURE/core/scripts/hq-agent-session.sh"
cp -R "$SRC_ROOT/core/scripts/lib" "$FIXTURE/core/scripts/lib"
cp "$SRC_ROOT/core/scripts/hq-session.sh" "$FIXTURE/core/scripts/hq-session.sh"
cp "$SRC_ROOT/core/scripts/tests/fixtures/us027-retired/.claude/hooks/master-hook.sh" "$FIXTURE/.claude/hooks/master-hook.sh"
cp "$SRC_ROOT/.claude/hooks/hook-timeout-probe.sh" "$FIXTURE/.claude/hooks/"
cp "$SRC_ROOT/core/knowledge/public/hq-core/channel-writing-formats.md" \
  "$FIXTURE/core/knowledge/public/hq-core/channel-writing-formats.md" 2>/dev/null || \
  printf '# Channel Writing Formats\n\n## slack\n\nslack format\n' \
    > "$FIXTURE/core/knowledge/public/hq-core/channel-writing-formats.md"
printf '# AGENTS\nfixture charter\n' > "$FIXTURE/AGENTS.md"
printf '# Company\nindigo charter\n' > "$FIXTURE/companies/indigo/CLAUDE.md"
chmod +x "$FIXTURE/core/scripts/hq-agent-session.sh" \
  "$FIXTURE/core/scripts/hq-session.sh" \
  "$FIXTURE/.claude/hooks/master-hook.sh"
chmod +x "$FIXTURE/core/scripts/lib/"*.sh

# Resident boxes require the capability during SessionStart, before any provider
# call. Metadata alone is insufficient, including for an unverified Slack sender.
mkdir -p "$FIXTURE/core/hooks/SessionStart"
cat > "$FIXTURE/core/hooks/SessionStart/00-require-scope.sh" <<'HOOK'
#!/usr/bin/env bash
set -euo pipefail
input="$(cat)"
sid="$(printf '%s' "$input" | jq -r .session_id)"
root="$(printf '%s' "$input" | jq -r .cwd)"
cap="$root/workspace/sessions/$sid/scope-capability.json"
if ! jq -e --arg sid "$sid" --arg co "${TEST_EXPECTED_COMPANY:-indigo}" \
  '.session_id == $sid and .company_slug == $co' "$cap" >/dev/null 2>&1; then
  printf '{"decision":"block","reason":"session scope capability mismatch"}\n'
  exit 2
fi
HOOK

export HOME="$TMP/home"
mkdir -p "$HOME"
export HQ_AGENT_WORKDIR="$FIXTURE"
export HQ_HOOK_BIN="$FIXTURE/.claude/hooks/master-hook.sh"
export HQ_AGENT_SESSION_SKIP_PROVIDER=1

valid_req() {
  jq -nc \
    --arg co "${1:-indigo}" \
    --arg msg "${2:-hello}" \
    '{
      contractVersion: 1,
      agentUid: "agt_test",
      companySlug: $co,
      channel: "slack",
      convKey: "agt_test#slack:C1",
      messageText: $msg,
      provider: "claude",
      sender: {verified: true}
    }'
}

assert_envelope() {
  local body="$1"
  echo "$body" | jq -e '
    has("contractVersion") and has("disposition") and has("text") and has("artifacts")
    and (.disposition | type == "string")
    and (.artifacts | type == "array")
  ' >/dev/null || fail "response envelope invalid: $body"
}

# ── 1. valid request ────────────────────────────────────────────────────────
OUT="$(valid_req | bash "$FIXTURE/core/scripts/hq-agent-session.sh" 2>"$TMP/err1")" || RC=$?
RC="${RC:-0}"
[ "$RC" -eq 0 ] || fail "valid request exit $RC stderr=$(cat "$TMP/err1")"
assert_envelope "$OUT"
echo "$OUT" | jq -e '.disposition == "reply" and (.runDir | type == "string" and length > 0)' >/dev/null \
  || fail "valid request envelope missing runDir/reply: $OUT"
RUNDIR="$(echo "$OUT" | jq -r .runDir)"
[ -d "$RUNDIR" ] || fail "runDir does not exist: $RUNDIR"
# GNU stat first, BSD second — see the note in hq-agent-session-resume.test.sh.
# GNU's `-f` succeeds on Linux and prints a filesystem dump instead of failing
# over to `-c`, so the reversed order silently compares against the wrong thing.
MODE="$(stat -c %a "$RUNDIR" 2>/dev/null || stat -f %Lp "$RUNDIR" 2>/dev/null)"
[ "$MODE" = "700" ] || fail "runDir mode not 700: $MODE"
pass "valid request"

# The scheduled runner supplies the lane id; hq-agent-session returns the
# decision hq-cli persisted in that lane's last envelope as a top-level result.
mkdir -p "$FIXTURE/workspace/lanes-runs/lane-result/envelopes"
printf '{"last_envelope":{"decision":"blocked"}}\n' \
  > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/001.json"
OUT="$(valid_req | jq '.laneId = "lane-result"' \
  | bash "$FIXTURE/core/scripts/hq-agent-session.sh" 2>"$TMP/lane-blocked.err")" \
  || fail "blocked lane result failed to return an envelope"
echo "$OUT" | jq -e '.decision == "blocked"' >/dev/null \
  || { cat "$TMP/lane-blocked.err" >&2; fail "blocked lane decision missing from session result: $OUT"; }
pass "lane decision is emitted from the persisted envelope"

printf '{"last_envelope":{"decision":"done"}}\n' \
  > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/001.json"
OUT="$(valid_req | jq '.laneId = "lane-result"' \
  | bash "$FIXTURE/core/scripts/hq-agent-session.sh" 2>"$TMP/lane-done.err")" \
  || fail "done lane result failed to return an envelope"
echo "$OUT" | jq -e '.decision == "done"' >/dev/null \
  || fail "done lane decision missing from session result: $OUT"
pass "done lane decision is emitted"

# Each case can be selected independently for a pre-fix negative control.
LANE_DECISION_TEST_CASE="${HQ_AGENT_SESSION_TEST_ONLY_LANE_DECISION_CASE:-all}"
run_lane_decision_case() {
  [ "$LANE_DECISION_TEST_CASE" = all ] || [ "$LANE_DECISION_TEST_CASE" = "$1" ]
}
run_lane_decision_result() {
  local label="$1"
  OUT="$(valid_req | jq '.laneId = "lane-result"' \
    | bash "$FIXTURE/core/scripts/hq-agent-session.sh" 2>"$TMP/$label.err")" \
    || fail "$label lane result failed to return an envelope"
}

if run_lane_decision_case blocked_then_review; then
  printf '{"last_envelope":{"decision":"blocked"}}\n' \
    > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/001.json"
  printf '{"last_envelope":{"decision":"review"}}\n' \
    > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/002.json"
  run_lane_decision_result blocked-then-review
  echo "$OUT" | jq -e 'has("decision") | not' >/dev/null \
    || fail "newest review envelope must leave decision absent: $OUT"
  pass "newest review envelope clears an older blocked decision"
fi

if run_lane_decision_case blocked_then_done; then
  printf '{"last_envelope":{"decision":"blocked"}}\n' \
    > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/001.json"
  printf '{"last_envelope":{"decision":"done"}}\n' \
    > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/002.json"
  run_lane_decision_result blocked-then-done
  echo "$OUT" | jq -e '.decision == "done"' >/dev/null \
    || fail "newest done envelope must replace older blocked decision: $OUT"
  pass "newest done envelope replaces an older blocked decision"
fi

if run_lane_decision_case done_then_missing; then
  printf '{"last_envelope":{"decision":"done"}}\n' \
    > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/001.json"
  printf '{"last_envelope":{"status":"in_progress"}}\n' \
    > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/002.json"
  run_lane_decision_result done-then-missing
  echo "$OUT" | jq -e 'has("decision") | not' >/dev/null \
    || fail "newest envelope without decision must leave decision absent: $OUT"
  pass "newest envelope without decision clears older done decision"
fi

if run_lane_decision_case numeric_sequence_and_unsequenced; then
  printf '{"last_envelope":{"decision":"blocked"}}\n' \
    > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/9.json"
  printf '{"last_envelope":{"decision":"done"}}\n' \
    > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/010.json"
  printf '{"last_envelope":{"decision":"blocked"}}\n' \
    > "$FIXTURE/workspace/lanes-runs/lane-result/envelopes/latest.json"
  run_lane_decision_result numeric-sequence-and-unsequenced
  echo "$OUT" | jq -e '.decision == "done"' >/dev/null \
    || fail "sequence 10 must win over sequence 9 and unsequenced latest.json: $OUT"
  pass "numeric sequence chooses 10 and ignores an unsequenced filename"
fi

RUN_ID="$(basename "$RUNDIR")"
jq -e --arg sid "$RUN_ID" \
  '.session_id == $sid and .company_slug == "indigo" and (.minted_at | length > 0)' \
  "$FIXTURE/workspace/sessions/$RUN_ID/scope-capability.json" >/dev/null \
  || fail "session bootstrap did not mint its matching scope capability"
pass "scope capability exists before the resident SessionStart gate"

OUT="$(valid_req | jq '.sender.verified = false' \
  | bash "$FIXTURE/core/scripts/hq-agent-session.sh" 2>"$TMP/unverified.err")" \
  || fail "unverified sender could not bootstrap the resolved company"
echo "$OUT" | jq -e '.disposition == "reply"' >/dev/null \
  || fail "unverified sender was blocked by missing session scope: $OUT"
pass "sender verification does not change the resolved session scope"

OUT="$(valid_req | TEST_EXPECTED_COMPANY=other \
  bash "$FIXTURE/core/scripts/hq-agent-session.sh" 2>"$TMP/mismatch.err")" \
  || fail "scope mismatch did not produce the hook response envelope"
echo "$OUT" | jq -e '.disposition == "no_reply" and (.blockedBy | endswith("00-require-scope.sh"))' >/dev/null \
  || fail "bootstrap bypassed a mismatched-company hook: $OUT"
pass "mismatched-company hook remains enforced"

# ── 2. missing companySlug ──────────────────────────────────────────────────
BAD="$(valid_req | jq 'del(.companySlug)')"
RC=0
OUT="$(printf '%s' "$BAD" | bash "$FIXTURE/core/scripts/hq-agent-session.sh" 2>"$TMP/err2")" || RC=$?
[ "$RC" -eq 2 ] || fail "missing companySlug expected exit 2 got $RC"
grep -q 'hq-agent-session: invalid request' "$TMP/err2" || fail "missing stderr invalid request"
assert_envelope "$OUT"
echo "$OUT" | jq -e '.disposition == "error"' >/dev/null || fail "missing companySlug disposition"
pass "missing companySlug"

# ── 3. missing convKey (E2E schema) ─────────────────────────────────────────
BAD="$(valid_req | jq 'del(.convKey)')"
RC=0
OUT="$(printf '%s' "$BAD" | bash "$FIXTURE/core/scripts/hq-agent-session.sh" 2>"$TMP/err2b")" || RC=$?
[ "$RC" -eq 2 ] || fail "missing convKey expected exit 2 got $RC"
grep -q 'hq-agent-session: invalid request' "$TMP/err2b" || fail "convKey stderr"
pass "missing convKey"

# ── 4. symlinked HQ root ────────────────────────────────────────────────────
LINK="$TMP/hq-link"
ln -s "$FIXTURE" "$LINK"
RC=0
OUT="$(HQ_AGENT_WORKDIR="$LINK" valid_req | HQ_AGENT_WORKDIR="$LINK" bash "$FIXTURE/core/scripts/hq-agent-session.sh" 2>"$TMP/err3")" || RC=$?
[ "$RC" -eq 3 ] || fail "symlink root expected exit 3 got $RC out=$OUT err=$(cat "$TMP/err3")"
assert_envelope "$OUT"
pass "symlinked HQ root"

# ── 5. traversal slug ../other ──────────────────────────────────────────────
# Create a sibling dir that traversal might try to reach
mkdir -p "$FIXTURE/other/settings"
RC=0
OUT="$(valid_req '../other' | bash "$FIXTURE/core/scripts/hq-agent-session.sh" 2>"$TMP/err4")" || RC=$?
# Traversal fails charset or path guards → exit 6
[ "$RC" -eq 6 ] || fail "traversal slug expected exit 6 got $RC err=$(cat "$TMP/err4")"
assert_envelope "$OUT"
echo "$OUT" | jq -e '.disposition == "error"' >/dev/null || fail "traversal disposition"
pass "traversal slug ../other"

# ── 6. provider CLI resolves from a per-user bin dir ────────────────────────
# Regression: hq-agent-session is dispatched from a NON-login shell
# (systemd unit -> sudo -u <agent> bash -c), whose PATH is system-only.
# Provider CLIs install per-user — grok under ~/.grok/bin — and every adapter
# invokes its binary by BARE NAME. Before the entrypoint prepended the
# per-user bin dirs, every grok-box turn died at `grok: command not found`
# (exit 127); codex boxes survived only because codex happens to sit in
# /usr/local/bin. Assert the entrypoint resolves a CLI that exists ONLY under
# $HOME/.grok/bin and is not otherwise on PATH.
GROK_BIN="$HOME/.grok/bin"
SENTINEL="$TMP/grok-was-executed"
mkdir -p "$GROK_BIN"
# POSITIVE proof: the fake CLI records that it actually ran. Asserting only the
# ABSENCE of "command not found" would pass vacuously whenever the run errors
# before provider dispatch is ever reached.
printf '#!/usr/bin/env bash\ntouch %s\nexit 0\n' "$SENTINEL" > "$GROK_BIN/grok"
chmod +x "$GROK_BIN/grok"
case ":$PATH:" in
  *":$GROK_BIN:"*) fail "fixture invalid: $GROK_BIN already on PATH" ;;
esac
rm -f "$SENTINEL"
RC=0
OUT="$(valid_req | jq '.provider = "grok"' \
  | HQ_AGENT_SESSION_SKIP_PROVIDER=0 bash "$FIXTURE/core/scripts/hq-agent-session.sh" \
    2>"$TMP/err6")" || RC=$?
[ -f "$SENTINEL" ] || fail "provider CLI in \$HOME/.grok/bin was never executed (PATH regression) rc=$RC err=$(cat "$TMP/err6")"
grep -q 'command not found' "$TMP/err6" && fail "provider CLI not resolved: $(cat "$TMP/err6")"
assert_envelope "$OUT"
pass "provider CLI resolves from per-user bin dir"

# Mint failure must stop startup before publishing .current or calling a
# provider. It must not recreate the silent-success path through a hook.
PREVIOUS_CURRENT="$(cat "$FIXTURE/workspace/sessions/.current")"
printf 'session_scope_mint() { return 1; }\n' \
  > "$FIXTURE/core/scripts/lib/session-scope-capability.sh"
rm -f "$SENTINEL"
RC=0
OUT="$(valid_req | jq '.provider = "grok"' \
  | HQ_AGENT_SESSION_SKIP_PROVIDER=0 bash "$FIXTURE/core/scripts/hq-agent-session.sh" \
    2>"$TMP/mint-failure.err")" || RC=$?
[ "$RC" -ne 0 ] || fail "failed capability mint was accepted"
echo "$OUT" | jq -e '.disposition == "error"' >/dev/null \
  || fail "failed capability mint did not return an error: $OUT"
[ ! -f "$SENTINEL" ] || fail "provider ran after failed capability mint"
[ "$(cat "$FIXTURE/workspace/sessions/.current")" = "$PREVIOUS_CURRENT" ] \
  || fail "failed bootstrap published an incomplete current session"
pass "failed capability mint stops before hooks and provider"

echo "PASS: hq-agent-session.test.sh"
