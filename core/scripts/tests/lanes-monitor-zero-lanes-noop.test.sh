#!/usr/bin/env bash
# hq-core: public
# Zero-lane no-op contract for the monitor reminder hooks.
#
# In default /conduct mode (conduct.runner = subagent) no lane record is ever
# written, so these hooks must stay silent and must not start hq:
#   - .claude/hooks/hq-monitor-session-hook.sh and .claude/hooks/hq-monitor-guard.sh
#     emit no reminder and start no hq process for a session with no lanes.
#   - core/scripts/lib/lanes-senior-monitor.sh emits no reminder for a session
#     that leads no lane.
#   - The registry still lists every one of these hooks, and the Stop lanes row.
#
# The Stop gate cases went with the gate's shell script, retired in US-062:
# hq-cli's native Stop port (crates/hq-hook/src/stop/lanes.rs) answers that
# registry row and its tests cover the zero-lane pass.
set -uo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
TMP="$(mktemp -d)"
cleanup() {
  chmod -R u+rwx "$TMP" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  ok - $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL - $1" >&2; }
assert_empty() { if [ -z "$1" ]; then pass "$2"; else fail "$2 (got: $1)"; fi; }
assert_contains() { case "$1" in *"$2"*) pass "$3" ;; *) fail "$3 (missing '$2' in: $1)" ;; esac; }
assert_not_contains() { case "$1" in *"$2"*) fail "$3 (unexpected '$2' in: $1)" ;; *) pass "$3" ;; esac; }
assert_eq() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (want '$2', got '$1')"; fi; }

command -v jq >/dev/null 2>&1 || { echo "FAIL: jq is required" >&2; exit 1; }
JQ_DIR="$(dirname "$(command -v jq)")"

# The id avoids the word "lane" so the guard wording check below sees only
# the hook's own text.
SID="senior-under-test"
OTHER_SID="another-senior"

# ---------------------------------------------------------------------------
# Stub hq: logs every call; behaviour comes from $STUB_MODE_FILE.
BIN="$TMP/bin"
NO_HQ="$TMP/no-hq"
EMPTY_DIR="$TMP/empty-install-dir"
STUB_LOG="$TMP/hq.calls"
STUB_MODE_FILE="$TMP/hq.mode"
mkdir -p "$BIN" "$NO_HQ" "$EMPTY_DIR"
cat > "$BIN/hq" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ZL_STUB_LOG"
mode="$(cat "$ZL_STUB_MODE_FILE" 2>/dev/null || echo pass)"
case "$1 ${2:-}" in
  "runners monitor-check")
    case "$mode" in
      uncovered)
        printf '%s\n' '{"action":"monitor-check","active_lane_ids":["lane-a"],"uncovered_lane_ids":["lane-a"],"monitor_calls":[{"command":"hq runners watch lane-a","timeout_ms":1800000,"persistent":true}]}'
        exit 2 ;;
      error) echo "stub monitor-check failure" >&2; exit 1 ;;
      *) printf '%s\n' '{"action":"monitor-check","active_lane_ids":[],"uncovered_lane_ids":[]}'; exit 0 ;;
    esac ;;
  "monitor enabled") [ "$mode" = monitor-enabled ] && exit 0; exit 1 ;;
  "monitor drain") printf '%s\n' 'STUB-MONITOR-DRAIN'; exit 0 ;;
  "--help "*) printf '%s\n' 'Commands:' '  lanes' '  monitor'; exit 0 ;;
esac
exit 0
SH
chmod 755 "$BIN" "$BIN/hq"
export ZL_STUB_LOG="$STUB_LOG" ZL_STUB_MODE_FILE="$STUB_MODE_FILE"

reset_stub() { : > "$STUB_LOG"; printf '%s\n' "${1:-pass}" > "$STUB_MODE_FILE"; }
stub_calls() { cat "$STUB_LOG" 2>/dev/null; }

PATH_WITH_HQ="$BIN:$JQ_DIR:/usr/bin:/bin"

# ---------------------------------------------------------------------------
# Fixture HQ root: the monitor hooks, the hq resolver (install dirs pinned to an empty dir),
# the conduct runner resolver, and the shipped orchestrator settings.
ROOT="$TMP/hq"
LANES="$ROOT/workspace/lanes/lanes"
mkdir -p "$ROOT/.claude/hooks" "$ROOT/core/scripts/lib" "$ROOT/core/settings" "$LANES"
cp "$SRC/.claude/hooks/hq-monitor-session-hook.sh" \
   "$SRC/.claude/hooks/hq-monitor-guard.sh" \
   "$SRC/.claude/hooks/hq-monitor-hook-lib.sh" \
   "$SRC/.claude/hooks/hook-gate.sh" \
   "$SRC/.claude/hooks/hook-timeout-probe.sh" \
   "$ROOT/.claude/hooks/"
cp "$SRC/core/scripts/hook-lib.sh" "$SRC/core/scripts/conduct-runner-resolve.sh" "$ROOT/core/scripts/"
cp "$SRC/core/scripts/lib/lanes-senior-monitor.sh" "$SRC/core/scripts/lib/session-auto-bind.sh" "$ROOT/core/scripts/lib/"
cp "$SRC/core/settings/orchestrator.yaml" "$ROOT/core/settings/orchestrator.yaml"
awk -v d="$EMPTY_DIR" '/# HQ_BIN_DEFAULT_DIRS$/ { print "  dirs=\"" d "\" # HQ_BIN_DEFAULT_DIRS"; next } { print }' \
  "$SRC/core/scripts/lib/resolve-hq-bin.sh" > "$ROOT/core/scripts/lib/resolve-hq-bin.sh"
grep -qF "dirs=\"$EMPTY_DIR\" # HQ_BIN_DEFAULT_DIRS" "$ROOT/core/scripts/lib/resolve-hq-bin.sh" \
  || { echo "FAIL: could not pin resolve-hq-bin.sh install dirs" >&2; exit 1; }

RUNNER_NOW="$(sh "$ROOT/core/scripts/conduct-runner-resolve.sh" --session-id "$SID" --root "$ROOT" 2>/dev/null)"
assert_eq "$RUNNER_NOW" "subagent" "fixture resolves the shipped default runner (subagent)"

lane_record() { # id state senior-id
  jq -cn --arg id "$1" --arg st "$2" --arg sid "$3" \
    '{lane_id:$id,state:$st,senior:{kind:"session",id:$sid}}' > "$LANES/$1.json"
}
reset_store() {
  chmod u+rwx "$LANES" 2>/dev/null || true
  rm -rf "$LANES"
  mkdir -p "$LANES"
}
set_runner() { # subagent | runner
  awk -v r="$1" '/^conduct:/ {on=1; print; next}
    on && /^[^ #]/ {on=0}
    on && /^  runner:/ {print "  runner: " r; next}
    {print}' "$SRC/core/settings/orchestrator.yaml" > "$ROOT/core/settings/orchestrator.yaml"
  assert_eq "$(sh "$ROOT/core/scripts/conduct-runner-resolve.sh" --session-id "$SID" --root "$ROOT" 2>/dev/null)" "$1" \
    "fixture runner set to $1"
}

echo "== Monitor reminder hooks: zero lanes, runner subagent"

reset_store
set_runner subagent

# run_hook SCRIPT PAYLOAD [ARGS...] -> HRC, HOUT, HERR
run_hook() {
  local script="$1" payload="$2"
  shift 2
  HRC=0
  printf '%s' "$payload" | env -u HQ_LANE_ID -u HQ_CHECKPOINT_RUNTIME \
    HQ_ROOT="$ROOT" CLAUDE_PROJECT_DIR="$ROOT" HOME="$TMP/home" TMPDIR="$TMP" \
    XDG_CACHE_HOME="$TMP/cache" PATH="$PATH_WITH_HQ" \
    bash "$script" "$@" >"$TMP/hook.out" 2>"$TMP/hook.err" || HRC=$?
  HOUT="$(cat "$TMP/hook.out")"
  HERR="$(cat "$TMP/hook.err")"
}

SESSION_HOOK="$ROOT/.claude/hooks/hq-monitor-session-hook.sh"
GUARD="$ROOT/.claude/hooks/hq-monitor-guard.sh"
REMINDER="$ROOT/core/scripts/lib/lanes-senior-monitor.sh"

for event in PreToolUse UserPromptSubmit; do
  reset_stub monitor-enabled
  run_hook "$SESSION_HOOK" "$(jq -cn --arg sid "$SID" --arg e "$event" '{session_id:$sid,hook_event_name:$e,prompt:"hello"}')" drain "$event"
  assert_eq "$HRC" "0" "hq-monitor-session-hook $event: exit 0"
  assert_empty "$HOUT" "hq-monitor-session-hook $event: no reminder"
  assert_empty "$(stub_calls)" "hq-monitor-session-hook $event: no hq call"
done

# Positive control: the same hook does deliver once this session has a monitor.
mkdir -p "$ROOT/workspace/monitors/sessions/claude-$SID/active"
: > "$ROOT/workspace/monitors/sessions/claude-$SID/active/m1"
reset_stub monitor-enabled
run_hook "$SESSION_HOOK" "$(jq -cn --arg sid "$SID" '{session_id:$sid,hook_event_name:"PreToolUse"}')" drain PreToolUse
assert_contains "$(stub_calls)" "monitor drain" "hq-monitor-session-hook control: an active monitor reaches hq monitor drain"
rm -rf "$ROOT/workspace/monitors"

for cmd in 'ls -la' 'git status' 'hq runners list' 'echo done'; do
  reset_stub monitor-enabled
  run_hook "$GUARD" "$(jq -cn --arg sid "$SID" --arg c "$cmd" '{session_id:$sid,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}')"
  assert_eq "$HRC" "0" "hq-monitor-guard '$cmd': exit 0"
  assert_empty "$HOUT" "hq-monitor-guard '$cmd': no reminder"
  assert_empty "$(stub_calls)" "hq-monitor-guard '$cmd': no hq call"
done

# The guard's only output is its foreground-wait block, and that text never
# mentions lanes.
reset_stub monitor-enabled
run_hook "$GUARD" "$(jq -cn --arg sid "$SID" '{session_id:$sid,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"sleep 900"}}')"
assert_contains "$HOUT" '"permissionDecision":"deny"' "hq-monitor-guard control: a long foreground wait is still denied"
assert_not_contains "$(printf '%s' "$HOUT" | tr '[:upper:]' '[:lower:]')" "lane" "hq-monitor-guard wait block does not mention lanes"

for event in SessionStart UserPromptSubmit; do
  lane_record other-running running "$OTHER_SID"
  reset_stub
  run_hook "$REMINDER" "$(jq -cn --arg sid "$SID" '{session_id:$sid,engine:"claude"}')" "$event"
  assert_eq "$HRC" "0" "lanes senior reminder $event: exit 0"
  assert_empty "$HOUT" "lanes senior reminder $event: no reminder"
  assert_empty "$(stub_calls)" "lanes senior reminder $event: no hq call"
  reset_store
done

echo "== Registry: every hook is still registered"

REGISTRY="$SRC/.claude/hooks/hook-registry.json"
registered() { # event id script [args-json]
  jq -e --arg e "$1" --arg id "$2" --arg s "$3" --argjson a "${4:-null}" \
    '[.hooks[$e][]?.hooks[]? | select(.id == $id and .script == $s and (.args // null) == $a and .gated == true)] | length == 1' \
    "$REGISTRY" >/dev/null
}
registered Stop lanes-senior-monitor-stop-gate .claude/hooks/lanes-senior-monitor-stop-gate.sh \
  && pass "registry: Stop lanes-senior-monitor-stop-gate" || fail "registry: Stop lanes-senior-monitor-stop-gate missing or changed"
registered PreToolUse hq-monitor-session-hook .claude/hooks/hq-monitor-session-hook.sh '["drain","PreToolUse"]' \
  && pass "registry: PreToolUse hq-monitor-session-hook" || fail "registry: PreToolUse hq-monitor-session-hook missing or changed"
registered UserPromptSubmit hq-monitor-session-hook .claude/hooks/hq-monitor-session-hook.sh '["drain","UserPromptSubmit"]' \
  && pass "registry: UserPromptSubmit hq-monitor-session-hook" || fail "registry: UserPromptSubmit hq-monitor-session-hook missing or changed"
registered PreToolUse hq-monitor-guard .claude/hooks/hq-monitor-guard.sh \
  && pass "registry: PreToolUse hq-monitor-guard" || fail "registry: PreToolUse hq-monitor-guard missing or changed"
for f in hq-monitor-session-hook.sh hq-monitor-guard.sh; do
  [ -f "$SRC/.claude/hooks/$f" ] && pass "hook file present: $f" || fail "hook file removed: $f"
done

echo
echo "lanes-monitor-zero-lanes-noop: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
