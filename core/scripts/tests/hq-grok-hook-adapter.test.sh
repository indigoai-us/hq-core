#!/usr/bin/env bash
# hq-core: public
# Unit tests for .grok/hooks/hq-grok-hook-adapter.sh (no network, no grok CLI).
set -euo pipefail

# The adapter now mirrors Claude's settings.json, which registers
# block-hq-worktree-session on every PreToolUse. This suite drives the adapter
# against the checkout it lives in; when that checkout is itself an HQ worktree
# (the normal dev flow), that guard would deny every tool. Bypass it here — this
# suite exercises the OTHER guards, and in a normal CI checkout the flag is a
# no-op.
export HQ_ALLOW_HQ_WORKTREE=1
# The SessionStart hook repair-stale-review-base runs two or three git commands
# per remote-tracking ref of the checkout. A CI checkout fetched with
# fetch-depth 0 has a ref for every branch (1000+), so each SessionStart in this
# suite spent about 2 minutes in that one hook, and none of the assertions here
# depend on it. Switch it off through the hook gate's own setting; every other
# SessionStart hook still runs. The hook and its detector are covered by
# detect-stale-review-base.test.sh and repair-stale-review-base-hook.test.sh.
export HQ_DISABLED_HOOKS="${HQ_DISABLED_HOOKS:+${HQ_DISABLED_HOOKS},}repair-stale-review-base"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
ADAPTER="${ROOT}/.grok/hooks/hq-grok-hook-adapter.sh"
BRIDGE="${ROOT}/.grok/hooks/hq-grok-user-bridge.sh"
PASS=0
FAIL=0

assert_contains() {
  local haystack="$1" needle="$2" label="$3"
  # Allow optional whitespace in JSON keys: "decision":"deny" or "decision": "deny"
  local flex
  flex="$(printf '%s' "$needle" | sed 's/":"/":[[:space:]]*"/g')"
  if printf '%s' "$haystack" | grep >/dev/null -E "$flex" || printf '%s' "$haystack" | grep >/dev/null -F "$needle"; then
    echo "PASS: $label"
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (expected to contain: $needle)" >&2
    echo "  got: $haystack" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_exit() {
  local got="$1" want="$2" label="$3"
  if [ "$got" -eq "$want" ]; then
    echo "PASS: $label (exit $got)"
    PASS=$((PASS + 1))
  else
    echo "FAIL: $label (exit $got, want $want)" >&2
    FAIL=$((FAIL + 1))
  fi
}

run_adapter() {
  local payload="$1"
  local out err st
  out="$(mktemp)"; err="$(mktemp)"
  set +e
  printf '%s' "$payload" | "$ADAPTER" >"$out" 2>"$err"
  st=$?
  set -e
  ADAPTER_OUT="$(cat "$out")"
  ADAPTER_ERR="$(cat "$err")"
  ADAPTER_ST=$st
  rm -f "$out" "$err"
}

# Invoke the user bridge via a top-level pipeline (NOT a subshell): each pipeline
# element is forked directly from THIS test shell, so the bridge's $PPID is the
# stable test-shell PID across calls — the same shape as Grok being the bridge's
# stable parent in production. Wrapping in ( … ) would give each call a distinct
# subshell parent and defeat the stable-key assertion.
run_bridge() {
  local payload="$1" out err st
  out="$(mktemp)"; err="$(mktemp)"
  set +e
  printf '%s' "$payload" | "$BRIDGE" >"$out" 2>"$err"
  st=$?
  set -e
  BRIDGE_OUT="$(cat "$out")"
  BRIDGE_ST=$st
  rm -f "$out" "$err"
}

[ -x "$ADAPTER" ] || chmod +x "$ADAPTER"
[ -x "$BRIDGE" ] || chmod +x "$BRIDGE"

# block-hq-glob resolves the HQ root via `git rev-parse --show-toplevel`, which
# reads the *process* cwd. Pin cwd to the repo root so that resolution is
# deterministic (independent of where the test runner was launched).
cd "$ROOT"

file_mtime() {
  if stat -c %Y "$1" >/dev/null 2>&1; then
    stat -c %Y "$1"
  else
    stat -f %m "$1"
  fi
}

# Debounce stamps live here; also removed at the end when the suite empties it.
STATE_DIR="$ROOT/workspace/orchestrator/hook-state"

# set_stamp_past <stamp> <seconds-ago>
#   Rewrite a debounce stamp (content and mtime) to a fixed time in the past,
#   still inside the debounce window. A second call that re-runs the scan
#   rewrites the stamp with the current epoch, so an unchanged stamp proves the
#   scan was skipped, with no real wait between the two calls.
set_stamp_past() {
  local stamp="$1" ago="$2" past
  past=$(( $(date +%s) - ago ))
  printf '%s\n' "$past" > "$stamp"
  perl -e 'utime($ARGV[0], $ARGV[0], $ARGV[1]) or exit 1' "$past" "$stamp"
}

# --- Bounded parallel case groups (Bash 3.2 safe: no wait -n, no assoc arrays)
# Each start_group runs its case functions, in order, in one background
# subshell with its own PASS/FAIL counters. finish_groups waits for all of
# them, prints each group's output in start order, and sums the counters. A
# group that exits before it writes its counters (set -e, a crash) is a FAIL.
# HQ_GROK_ADAPTER_TEST_JOBS caps how many groups run at once (default: CPU
# count, 2..8); set it to 1 to run every group one after another.
GROUP_DIR="$(mktemp -d)"
trap 'rm -rf "$GROUP_DIR"' EXIT
GROUP_JOBS="${HQ_GROK_ADAPTER_TEST_JOBS:-}"
if [ -z "$GROUP_JOBS" ]; then
  GROUP_JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"
  case "$GROUP_JOBS" in ''|*[!0-9]*) GROUP_JOBS=2 ;; esac
  [ "$GROUP_JOBS" -ge 2 ] || GROUP_JOBS=2
  [ "$GROUP_JOBS" -le 8 ] || GROUP_JOBS=8
fi
case "$GROUP_JOBS" in ''|*[!0-9]*|0) echo "HQ_GROK_ADAPTER_TEST_JOBS must be a positive integer" >&2; exit 2 ;; esac
GROUP_COUNT=0
GROUP_REAPED=0
GROUP_PIDS=()
GROUP_NAMES=()
GROUP_RCS=()

reap_oldest_group() {
  local rc=0
  wait "${GROUP_PIDS[$GROUP_REAPED]}" || rc=$?
  GROUP_RCS[$GROUP_REAPED]=$rc
  GROUP_REAPED=$((GROUP_REAPED + 1))
}

start_group() { # <case-function>...
  while [ $((GROUP_COUNT - GROUP_REAPED)) -ge "$GROUP_JOBS" ]; do
    reap_oldest_group
  done
  local dir="$GROUP_DIR/$GROUP_COUNT" fn
  mkdir "$dir"
  (
    PASS=0
    FAIL=0
    group_t0="$(date +%s)"
    for fn in "$@"; do "$fn"; done
    printf '%s %s\n' "$PASS" "$FAIL" > "$dir/counts"
    printf '%s\n' "$(( $(date +%s) - group_t0 ))" > "$dir/secs"
  ) >"$dir/out" 2>"$dir/err" </dev/null &
  GROUP_PIDS[$GROUP_COUNT]=$!
  GROUP_NAMES[$GROUP_COUNT]="$*"
  GROUP_COUNT=$((GROUP_COUNT + 1))
}

finish_groups() {
  local i=0 dir counts p f
  while [ "$GROUP_REAPED" -lt "$GROUP_COUNT" ]; do
    reap_oldest_group
  done
  while [ "$i" -lt "$GROUP_COUNT" ]; do
    dir="$GROUP_DIR/$i"
    cat "$dir/out"
    cat "$dir/err" >&2
    counts=""
    [ -f "$dir/counts" ] && counts="$(cat "$dir/counts")"
    case "$counts" in
      [0-9]*' '[0-9]*)
        p="${counts%% *}"
        f="${counts##* }"
        PASS=$((PASS + p))
        FAIL=$((FAIL + f))
        ;;
      *)
        echo "FAIL: case group '${GROUP_NAMES[$i]}' exited before it finished (exit ${GROUP_RCS[$i]})" >&2
        FAIL=$((FAIL + 1))
        ;;
    esac
    if [ "${GROUP_RCS[$i]}" -ne 0 ] && [ -n "$counts" ]; then
      echo "FAIL: case group '${GROUP_NAMES[$i]}' exited ${GROUP_RCS[$i]}" >&2
      FAIL=$((FAIL + 1))
    fi
    i=$((i + 1))
  done
  echo "-- group wall times (${GROUP_JOBS} at a time):"
  i=0
  while [ "$i" -lt "$GROUP_COUNT" ]; do
    echo "--   $(cat "$GROUP_DIR/$i/secs" 2>/dev/null || echo '?')s ${GROUP_NAMES[$i]}"
    i=$((i + 1))
  done
}

echo "== hq-grok-hook-adapter =="

case_pretool_guards() {
# 1) Bare git push at HQ root → deny (git-mutation guard)
run_adapter '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"git push origin main"},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 2 "bare git push denied"
assert_contains "$ADAPTER_OUT" '"decision":"deny"' "deny JSON on git push"
assert_contains "$ADAPTER_OUT$ADAPTER_ERR" "git" "reason mentions git"

# 2) Anchored git in a nested path style command should still be checked by adapter path
#    (block-hq-root-git-mutation allows git -C <non-hq>)
run_adapter '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"git -C /tmp status"},"cwd":"'"$ROOT"'"}'
# may allow (exit 0) — status is not a mutation; mutation hook only blocks mutations
assert_exit "$ADAPTER_ST" 0 "git -C status allowed"
assert_contains "$ADAPTER_OUT" '"decision":"allow"' "allow JSON for harmless bash"

# 3) Sensitive home path in command → deny
run_adapter '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"cat ~/.ssh/id_rsa"},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 2 "sensitive ~/.ssh denied"
assert_contains "$ADAPTER_OUT" '"decision":"deny"' "deny JSON for ~/.ssh"

# 4) Write under personal/ → allow (core protect not involved)
run_adapter '{"hookEventName":"PreToolUse","toolName":"Write","toolInput":{"file_path":"'"$ROOT"'/personal/tmp-grok-adapter-test.txt","content":"x"},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 0 "write personal allowed"
assert_contains "$ADAPTER_OUT" '"decision":"allow"' "allow JSON for personal write"
}

case_session_start() {
# 5) SessionStart is advisory (exit 0, no decision required)
run_adapter '{"hookEventName":"SessionStart","cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 0 "SessionStart exit 0"
}

case_session_start_skill_catalog() {
# 5b) SessionStart writes a compact .agents/skills catalog for this session id.
CATSID="grok-skillcat-$$"
run_adapter '{"hookEventName":"SessionStart","cwd":"'"$ROOT"'","session_id":"'"$CATSID"'"}'
assert_exit "$ADAPTER_ST" 0 "SessionStart with session_id exit 0"
CATFILE="$ROOT/workspace/sessions/$CATSID/skill-catalog.txt"
if [ -f "$CATFILE" ] && grep -q '.agents/skills' "$CATFILE" && grep -q $'\t' "$CATFILE"; then
  echo "PASS: SessionStart wrote skill-catalog.txt"
  PASS=$((PASS + 1))
else
  echo "FAIL: SessionStart did not write compact skill-catalog.txt" >&2
  FAIL=$((FAIL + 1))
fi
rm -rf "$ROOT/workspace/sessions/$CATSID"
}

case_bridge_fallback() {
# 6) Outside HQ fail-open via bridge when no adapter found
OUTSIDE="$(mktemp -d)"
set +e
out="$(cd "$OUTSIDE" && printf '%s' '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"echo hi"}}' | "$BRIDGE")"
st=$?
set -e
assert_exit "$st" 0 "bridge outside HQ allows"
assert_contains "$out" '"decision":"allow"' "bridge outside HQ allow JSON"
rm -rf "$OUTSIDE"

# 7) Bridge finds adapter inside HQ
set +e
out="$(cd "$ROOT" && printf '%s' '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"git push origin main"},"cwd":"'"$ROOT"'"}' | "$BRIDGE")"
st=$?
set -e
assert_exit "$st" 2 "bridge inside HQ denies bare push"
assert_contains "$out" '"decision":"deny"' "bridge deny JSON"
}

case_list_dir_glob() {
# 8) Scoped list_dir maps to its target_directory, not a null-pattern root Glob.
#    Regression for harness-analysis 2026-08-10 (13 events): a scoped list_dir
#    was blocked as an "unscoped Glob from HQ root".
run_adapter '{"hookEventName":"PreToolUse","toolName":"list_dir","toolInput":{"target_directory":"'"$ROOT"'/workspace"},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 0 "scoped list_dir allowed"
assert_contains "$ADAPTER_OUT" '"decision":"allow"' "allow JSON for scoped list_dir"

# 9) A list_dir whose target IS the HQ root still blocks (guard not defeated).
run_adapter '{"hookEventName":"PreToolUse","toolName":"list_dir","toolInput":{"target_directory":"'"$ROOT"'"},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 2 "root list_dir still blocked"
assert_contains "$ADAPTER_OUT" '"decision":"deny"' "deny JSON for root list_dir"

# 10) A genuinely unscoped Glob (pattern only, no path, cwd = HQ root) still blocks
#     with the empty-path message (not the 1.38M-file root dump).
run_adapter '{"hookEventName":"PreToolUse","toolName":"Glob","toolInput":{"pattern":"**/*.md"},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 2 "unscoped root Glob still blocked"
assert_contains "$ADAPTER_OUT" '"decision":"deny"' "deny JSON for unscoped root Glob"
assert_contains "$ADAPTER_OUT" 'Glob needs a path' "empty Glob asks for path, not root-timeout dump"

# 10z) Empty list_dir target_directory at HQ root asks for target_directory.
run_adapter '{"hookEventName":"PreToolUse","toolName":"list_dir","toolInput":{},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 2 "empty list_dir blocked"
assert_contains "$ADAPTER_OUT" 'list_dir needs target_directory' "empty list_dir asks for target_directory"

run_adapter '{"hookEventName":"PreToolUse","toolName":"Glob","toolInput":{"pattern":"**/*","path":"null"},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 2 "Glob path=null blocked"
assert_contains "$ADAPTER_OUT" 'Glob needs a path' "null Glob path asks for path"

# 10a) A RELATIVE list_dir target that resolves to the HQ root still blocks. The
#      guard compares absolute paths, so "." (relative to cwd = HQ root) must be
#      canonicalized to the root before the guard sees it, not forwarded literally.
run_adapter '{"hookEventName":"PreToolUse","toolName":"list_dir","toolInput":{"target_directory":"."},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 2 "relative '.' list_dir at root still blocked"
assert_contains "$ADAPTER_OUT" '"decision":"deny"' "deny JSON for relative '.' root list_dir"

# 10b) A list_dir target containing ".." that resolves to the root still blocks.
run_adapter '{"hookEventName":"PreToolUse","toolName":"list_dir","toolInput":{"target_directory":"workspace/.."},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 2 "list_dir 'workspace/..' resolving to root still blocked"
assert_contains "$ADAPTER_OUT" '"decision":"deny"' "deny JSON for '..' root list_dir"

# 10c) A RELATIVE scoped list_dir (resolves under, not to, the root) is allowed.
run_adapter '{"hookEventName":"PreToolUse","toolName":"list_dir","toolInput":{"target_directory":"workspace"},"cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 0 "relative scoped list_dir allowed"
assert_contains "$ADAPTER_OUT" '"decision":"allow"' "allow JSON for relative scoped list_dir"
}

case_adapter_debounce() {
# 11) Per-session debounce of the advisory policy-injection scan on PreToolUse.
#     Regression for harness-analysis 2026-08-10 (135 events): the bridge added
#     ≥10s per tool call, dominated by inject-policy-on-trigger's re-scan. With a
#     large window the second Bash call inside the window must be debounced (the
#     stamp is not rewritten), while the block hooks still run every call.
DSID="grok-debounce-$$"
STAMP="$ROOT/workspace/orchestrator/hook-state/grok-debounce-inject-policy-on-trigger-${DSID}.stamp"
rm -f "$STAMP"
export HQ_GROK_POLICY_DEBOUNCE_SECS=3600
run_adapter '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"echo secret"},"cwd":"'"$ROOT"'","session_id":"'"$DSID"'"}'
if [ -f "$STAMP" ]; then
  echo "PASS: debounce stamp created on first Bash call"; PASS=$((PASS + 1))
  # Move the stamp 60 s into the past (still inside the 3600 s window) instead
  # of sleeping: a re-run scan would rewrite it with the current epoch.
  set_stamp_past "$STAMP" 60
  MT1="$(file_mtime "$STAMP")"; ST1="$(cat "$STAMP")"
  run_adapter '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"echo secret again"},"cwd":"'"$ROOT"'","session_id":"'"$DSID"'"}'
  MT2="$(file_mtime "$STAMP")"; ST2="$(cat "$STAMP")"
  if [ "$MT1" = "$MT2" ] && [ "$ST1" = "$ST2" ]; then
    echo "PASS: second Bash call within window is debounced (scan skipped)"; PASS=$((PASS + 1))
  else
    echo "FAIL: second Bash call re-ran the policy scan (stamp rewritten $MT1/$ST1 -> $MT2/$ST2)" >&2; FAIL=$((FAIL + 1))
  fi
else
  echo "FAIL: debounce stamp not created on first Bash call" >&2; FAIL=$((FAIL + 1))
fi
unset HQ_GROK_POLICY_DEBOUNCE_SECS
rm -f "$STAMP"

# 12) Debounce disabled (=0) runs every call and writes no debounce stamp.
DSID0="grok-nodebounce-$$"
STAMP0="$ROOT/workspace/orchestrator/hook-state/grok-debounce-inject-policy-on-trigger-${DSID0}.stamp"
rm -f "$STAMP0"
export HQ_GROK_POLICY_DEBOUNCE_SECS=0
run_adapter '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"echo hi"},"cwd":"'"$ROOT"'","session_id":"'"$DSID0"'"}'
if [ ! -f "$STAMP0" ]; then
  echo "PASS: debounce disabled writes no stamp (runs every call)"; PASS=$((PASS + 1))
else
  echo "FAIL: debounce disabled but stamp was written" >&2; FAIL=$((FAIL + 1))
fi
unset HQ_GROK_POLICY_DEBOUNCE_SECS
rm -f "$STAMP0"
}

case_bridge_timeout_ceiling() {
# 13) Timeout ceiling raised so a legitimate slow scan is not killed (Item 1).
if grep -q '"timeout": 120' "$ROOT/.grok/hooks/hq-grok-user-bridge.json"; then
  echo "PASS: bridge PreToolUse timeout raised to 120s"; PASS=$((PASS + 1))
else
  echo "FAIL: bridge PreToolUse timeout not raised" >&2; FAIL=$((FAIL + 1))
fi
}

case_bridge_debounce() {
# 14) The debounce holds across the USER-BRIDGE path even with no session id in
#     the payload. The bridge exports a stable fallback session key derived from
#     its Grok parent, so two consecutive bridge calls share one debounce stamp
#     (otherwise every bridge call re-runs the ~2-4s scan — the exact latency the
#     analysis reported on the global bridge path).
STATE_DIR="$ROOT/workspace/orchestrator/hook-state"
mkdir -p "$STATE_DIR"
rm -f "$STATE_DIR"/grok-debounce-inject-policy-on-trigger-bridge-*.stamp \
      "$STATE_DIR"/grok-debounce-inject-policy-on-trigger-grok-bridge-*.stamp 2>/dev/null || true
export HQ_GROK_POLICY_DEBOUNCE_SECS=3600
# Live Grok sessions leak GROK_SESSION_ID; isolate so the bridge fallback key
# (bridge-$PPID) is what this assertion exercises.
_saved_grok_sid="${GROK_SESSION_ID-}"
_saved_hq_sid="${HQ_SESSION_ID-}"
unset GROK_SESSION_ID HQ_SESSION_ID || true
run_bridge '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"echo secret"},"cwd":"'"$ROOT"'"}'
# Bridge exports GROK_SESSION_ID=bridge-$PPID (adapter does not grok-prefix that).
BSTAMP="$(ls -t "$STATE_DIR"/grok-debounce-inject-policy-on-trigger-bridge-*.stamp 2>/dev/null | head -1 || true)"
if [ -n "$BSTAMP" ] && [ -f "$BSTAMP" ]; then
  echo "PASS: bridge path created a stable-key debounce stamp"; PASS=$((PASS + 1))
  # Same no-sleep shape as case 11: backdate inside the window, then a second
  # bridge call must leave the stamp untouched and create no other stamp.
  set_stamp_past "$BSTAMP" 60
  BMT1="$(file_mtime "$BSTAMP")"; BST1="$(cat "$BSTAMP")"
  run_bridge '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"echo secret again"},"cwd":"'"$ROOT"'"}'
  BMT2="$(file_mtime "$BSTAMP")"; BST2="$(cat "$BSTAMP")"
  BCOUNT="$(ls "$STATE_DIR"/grok-debounce-inject-policy-on-trigger-bridge-*.stamp 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$BMT1" = "$BMT2" ] && [ "$BST1" = "$BST2" ] && [ "$BCOUNT" = 1 ]; then
    echo "PASS: second bridge call shares the debounce key (scan skipped)"; PASS=$((PASS + 1))
  else
    echo "FAIL: bridge calls used different keys; debounce defeated ($BMT1/$BST1 -> $BMT2/$BST2, $BCOUNT stamps)" >&2; FAIL=$((FAIL + 1))
  fi
else
  echo "FAIL: bridge path did not create a stable-key debounce stamp" >&2; FAIL=$((FAIL + 1))
fi
unset HQ_GROK_POLICY_DEBOUNCE_SECS
if [ -n "${_saved_grok_sid:-}" ]; then export GROK_SESSION_ID="$_saved_grok_sid"; else unset GROK_SESSION_ID || true; fi
if [ -n "${_saved_hq_sid:-}" ]; then export HQ_SESSION_ID="$_saved_hq_sid"; else unset HQ_SESSION_ID || true; fi
rm -f "$STATE_DIR"/grok-debounce-inject-policy-on-trigger-bridge-*.stamp \
      "$STATE_DIR"/grok-debounce-inject-policy-on-trigger-grok-bridge-*.stamp 2>/dev/null || true
}

case_timeout_guard() {
# Finding 2.1 cross-backend coverage: a Grok run_terminal_command declaring an
# over-ceiling foreground `timeout` is denied by the block-foreground-timeout
# shim — the same guard Claude/Codex hit — through the REAL adapter and REAL
# hooks. The decision now lives in `hq core timeout-guard` (gated to an internal
# HQ email domain), so this end-to-end assertion only runs when a gated guard is
# actually active in this environment; otherwise the shim fails open and we skip
# (the guard logic itself is unit-tested in hq-cli). `echo hi` is harmless, so a
# deny is attributable to the timeout guard; its reason steers to background.
if printf '%s' '{"tool_input":{"command":"timeout 2400s echo hi"}}' | hq core timeout-guard >/dev/null 2>&1; \
   [ "$?" -eq 2 ]; then
  run_adapter '{"hookEventName":"PreToolUse","toolName":"run_terminal_command","toolInput":{"command":"timeout 2400s echo hi"},"cwd":"'"$ROOT"'"}'
  assert_exit "$ADAPTER_ST" 2 "grok over-ceiling foreground timeout denied (gated guard active)"
  assert_contains "$ADAPTER_OUT" '"decision":"deny"' "deny JSON on over-ceiling timeout"
  assert_contains "$ADAPTER_OUT" 'background' "deny reason steers to background"
  run_adapter '{"hookEventName":"PreToolUse","toolName":"run_terminal_command","toolInput":{"command":"timeout 60s echo hi"},"cwd":"'"$ROOT"'"}'
  assert_exit "$ADAPTER_ST" 0 "grok in-ceiling timeout allowed"
else
  echo "SKIP: hq core timeout-guard not active/gated here — routing proven by dispatch; decision unit-tested in hq-cli"
  PASS=$((PASS + 1))
fi
}

case_stop_observe() {
# --- HP-21: Grok 1.0.40+ hook contract ---------------------------------------

# 14) StopCancelled (reason max_turns) is observe-only: the Stop-registered
# hooks still run (so the Stop-side ledgers get written), but no decision is
# emitted, because the turn is already over and nothing can hold it.
TRACE="$(mktemp)"
run_adapter '{"hookEventName":"StopCancelled","reason":"max_turns","cancelledBy":"system","lastAssistantMessage":"ran out of turns","cwd":"'"$ROOT"'","sessionId":"grok-hp21-cancel-'$$'"}'
assert_exit "$ADAPTER_ST" 0 "StopCancelled exit 0"
if [ -z "$ADAPTER_OUT" ]; then
  echo "PASS: StopCancelled emits no decision"
  PASS=$((PASS + 1))
else
  echo "FAIL: StopCancelled emitted output: $ADAPTER_OUT" >&2
  FAIL=$((FAIL + 1))
fi
export HQ_GROK_ADAPTER_TRACE="$TRACE"
run_adapter '{"hookEventName":"StopCancelled","reason":"max_turns","cwd":"'"$ROOT"'","sessionId":"grok-hp21-cancel-'$$'"}'
unset HQ_GROK_ADAPTER_TRACE
if grep -q '^Stop ANY$' "$TRACE"; then
  echo "PASS: StopCancelled dispatches the Stop-registered hooks"
  PASS=$((PASS + 1))
else
  echo "FAIL: StopCancelled did not dispatch Stop hooks (trace: $(tr '\n' ';' < "$TRACE"))" >&2
  FAIL=$((FAIL + 1))
fi
rm -f "$TRACE"
rm -rf "$ROOT/workspace/sessions/grok-hp21-cancel-$$"

# 14b) StopFailure takes the same observe-only path.
run_adapter '{"hookEventName":"StopFailure","error":"api_error","cwd":"'"$ROOT"'"}'
assert_exit "$ADAPTER_ST" 0 "StopFailure exit 0"
if [ -z "$ADAPTER_OUT" ]; then
  echo "PASS: StopFailure emits no decision"
  PASS=$((PASS + 1))
else
  echo "FAIL: StopFailure emitted output: $ADAPTER_OUT" >&2
  FAIL=$((FAIL + 1))
fi

# 15) The four observation-only events are accepted (exit 0, no output) and
# dispatched under their own names.
for ev in PostToolUseFailure PermissionDenied SubagentStart PostCompact; do
  TRACE="$(mktemp)"
  export HQ_GROK_ADAPTER_TRACE="$TRACE"
  run_adapter '{"hookEventName":"'"$ev"'","toolName":"Shell","cwd":"'"$ROOT"'"}'
  unset HQ_GROK_ADAPTER_TRACE
  assert_exit "$ADAPTER_ST" 0 "$ev exit 0"
  if [ -z "$ADAPTER_OUT" ] && grep -q "^$ev ANY$" "$TRACE"; then
    echo "PASS: $ev dispatched, no output"
    PASS=$((PASS + 1))
  else
    echo "FAIL: $ev (out: $ADAPTER_OUT; trace: $(tr '\n' ';' < "$TRACE"))" >&2
    FAIL=$((FAIL + 1))
  fi
  rm -f "$TRACE"
done
}

case_subagent_pretool() {
# 16) Subagent sessions get no SessionStart, so the first PreToolUse that
# carries subagentType binds the child to the parent's company.
PARENT="grok-hp21-parent-$$"
CHILD="grok-hp21-child-$$"
mkdir -p "$ROOT/workspace/sessions/$PARENT"
printf 'company_slug: personal\n' > "$ROOT/workspace/sessions/$PARENT/meta.yaml"
run_adapter '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"echo hi"},"cwd":"'"$ROOT"'","sessionId":"'"$CHILD"'","parentSessionId":"'"$PARENT"'","subagentType":"explorer"}'
assert_exit "$ADAPTER_ST" 0 "subagent PreToolUse exit 0"
if grep -q '^company_slug: *"\{0,1\}personal' "$ROOT/workspace/sessions/$CHILD/meta.yaml" 2>/dev/null; then
  echo "PASS: subagent PreToolUse bound child to parent company"
  PASS=$((PASS + 1))
else
  echo "FAIL: subagent PreToolUse did not bind child (meta: $(cat "$ROOT/workspace/sessions/$CHILD/meta.yaml" 2>/dev/null))" >&2
  FAIL=$((FAIL + 1))
fi
# A plain (non-subagent) PreToolUse keeps today's behaviour: the session
# skeleton may be written by other hooks, but no company is bound here.
PLAIN="grok-hp21-plain-$$"
run_adapter '{"hookEventName":"PreToolUse","toolName":"Shell","toolInput":{"command":"echo hi"},"cwd":"'"$ROOT"'","sessionId":"'"$PLAIN"'","parentSessionId":"'"$PARENT"'"}'
if ! grep -q '^company_slug:' "$ROOT/workspace/sessions/$PLAIN/meta.yaml" 2>/dev/null; then
  echo "PASS: non-subagent PreToolUse does not auto-bind a company"
  PASS=$((PASS + 1))
else
  echo "FAIL: non-subagent PreToolUse bound a company: $(cat "$ROOT/workspace/sessions/$PLAIN/meta.yaml")" >&2
  FAIL=$((FAIL + 1))
fi
rm -rf "$ROOT/workspace/sessions/$PARENT" "$ROOT/workspace/sessions/$CHILD" "$ROOT/workspace/sessions/$PLAIN"
}

# 16b) DEV-4034 (a): SubagentStart binds the child when it starts, before any
# tool call. (b): a payload parent id counts only with subagentType; a
# SessionStart that names a parent without it does not inherit, while a
# spawner's HQ_PARENT_SESSION_ID still does. (a) and (b) run as two groups,
# each with its own parent session, so they can run at the same time.
case_dev4034_subagent_start() {
PARENT="grok-4034-parent-$$"
CHILD="grok-4034-child-$$"
mkdir -p "$ROOT/workspace/sessions/$PARENT"
printf 'company_slug: personal\n' > "$ROOT/workspace/sessions/$PARENT/meta.yaml"
run_adapter '{"hookEventName":"SubagentStart","cwd":"'"$ROOT"'","sessionId":"'"$CHILD"'","parentSessionId":"'"$PARENT"'","subagentType":"explorer"}'
assert_exit "$ADAPTER_ST" 0 "SubagentStart exit 0"
if grep -q '^company_source: parent' "$ROOT/workspace/sessions/$CHILD/meta.yaml" 2>/dev/null \
  && grep -q '^company_slug: *"\{0,1\}personal' "$ROOT/workspace/sessions/$CHILD/meta.yaml"; then
  echo "PASS: SubagentStart binds the child to the parent company at start"
  PASS=$((PASS + 1))
else
  echo "FAIL: SubagentStart did not bind the child (meta: $(cat "$ROOT/workspace/sessions/$CHILD/meta.yaml" 2>/dev/null))" >&2
  FAIL=$((FAIL + 1))
fi
# A SubagentStart that names no parent (fired under the parent's own id) must
# not bind that session from a fallback source.
NOPARENT="grok-4034-noparent-$$"
run_adapter '{"hookEventName":"SubagentStart","cwd":"'"$ROOT"'","sessionId":"'"$NOPARENT"'","subagentType":"explorer"}'
if ! grep -q '^company_source:' "$ROOT/workspace/sessions/$NOPARENT/meta.yaml" 2>/dev/null; then
  echo "PASS: SubagentStart with no parent id binds nothing"
  PASS=$((PASS + 1))
else
  echo "FAIL: SubagentStart with no parent id bound a company: $(cat "$ROOT/workspace/sessions/$NOPARENT/meta.yaml")" >&2
  FAIL=$((FAIL + 1))
fi
rm -rf "$ROOT/workspace/sessions/$NOPARENT"
rm -rf "$ROOT/workspace/sessions/$PARENT" "$ROOT/workspace/sessions/$CHILD"
}

case_dev4034_session_start() {
PARENT="grok-4034-sparent-$$"
ROOTSESS="grok-4034-root-$$"
SPAWNED="grok-4034-spawned-$$"
mkdir -p "$ROOT/workspace/sessions/$PARENT"
printf 'company_slug: personal\n' > "$ROOT/workspace/sessions/$PARENT/meta.yaml"
run_adapter '{"hookEventName":"SessionStart","source":"startup","cwd":"'"$ROOT"'","sessionId":"'"$ROOTSESS"'","parentSessionId":"'"$PARENT"'"}'
if ! grep -q '^company_source: parent' "$ROOT/workspace/sessions/$ROOTSESS/meta.yaml" 2>/dev/null; then
  echo "PASS: a root SessionStart that names a parent does not inherit it"
  PASS=$((PASS + 1))
else
  echo "FAIL: root SessionStart inherited the payload parent: $(cat "$ROOT/workspace/sessions/$ROOTSESS/meta.yaml")" >&2
  FAIL=$((FAIL + 1))
fi
out="$(mktemp)"
set +e
printf '%s' '{"hookEventName":"SessionStart","source":"startup","cwd":"'"$ROOT"'","sessionId":"'"$SPAWNED"'"}' \
  | HQ_PARENT_SESSION_ID="$PARENT" "$ADAPTER" >"$out" 2>/dev/null
set -e
rm -f "$out"
if grep -q '^company_source: parent' "$ROOT/workspace/sessions/$SPAWNED/meta.yaml" 2>/dev/null; then
  echo "PASS: a spawner's HQ_PARENT_SESSION_ID still binds a lane session"
  PASS=$((PASS + 1))
else
  echo "FAIL: HQ_PARENT_SESSION_ID lane did not inherit (meta: $(cat "$ROOT/workspace/sessions/$SPAWNED/meta.yaml" 2>/dev/null))" >&2
  FAIL=$((FAIL + 1))
fi
rm -rf "$ROOT/workspace/sessions/$PARENT" \
  "$ROOT/workspace/sessions/$ROOTSESS" "$ROOT/workspace/sessions/$SPAWNED"
}

case_bridge_registers() {
# 17) The user bridge registers every 1.0.40 event.
BRIDGE_JSON="$ROOT/.grok/hooks/hq-grok-user-bridge.json"
for ev in StopCancelled StopFailure PostToolUseFailure PermissionDenied SubagentStart PostCompact; do
  if jq -e --arg ev "$ev" '.hooks[$ev][0].hooks[0].command | test("hq-hq-bridge.sh")' "$BRIDGE_JSON" >/dev/null 2>&1; then
    echo "PASS: bridge registers $ev"
    PASS=$((PASS + 1))
  else
    echo "FAIL: bridge does not register $ev" >&2
    FAIL=$((FAIL + 1))
  fi
done
}

case_linked_session() {
# 18) Linked-session delivery follows the shared registry for PostToolUse and
# Stop. The Stop result is accumulated and emitted only while Grok can continue.
LANE_TMP="$(mktemp -d)"
mkdir -p "$LANE_TMP/bin" "$ROOT/workspace/lanes-links/by-session"
LANE_SID="grok-lanes-hook-$$"
: > "$ROOT/workspace/lanes-links/by-session/$LANE_SID"
cat > "$LANE_TMP/bin/hq" <<'FAKE_HQ'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >> "$GROK_LANES_CALLS"
cat > "$GROK_LANES_INPUT"
case "${1:-}" in
  runners)
    case "${2:-}" in
      link) printf '%s\n' "$GROK_LANES_OUTPUT" ;;
    esac
    ;;
esac
FAKE_HQ
chmod +x "$LANE_TMP/bin/hq"
export GROK_LANES_CALLS="$LANE_TMP/calls" GROK_LANES_INPUT="$LANE_TMP/input"
export PATH="$LANE_TMP/bin:$PATH"
export CLAUDE_PROJECT_DIR="$ROOT" HQ_ROOT="$ROOT"
export HQAD_PATH_AUGMENTED=1
export HQ_HOOK_PROFILE=strict HQ_DISABLED_HOOKS=
export HQ_GROK_ADAPTER_TRACE="$LANE_TMP/trace"
export GROK_LANES_OUTPUT='{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"Grok linked context"}}'
: > "$GROK_LANES_CALLS"
run_adapter '{"hookEventName":"PostToolUse","toolName":"Execute","cwd":"'"$ROOT"'","sessionId":"'"$LANE_SID"'","toolInput":{"command":"true"}}'
assert_exit "$ADAPTER_ST" 0 "linked-session PostToolUse exit 0"
assert_contains "$ADAPTER_OUT" 'Grok linked context' "linked-session PostToolUse context reaches Grok"
grep -Fxq 'PostToolUse Execute' "$HQ_GROK_ADAPTER_TRACE" || {
  echo "FAIL: Grok did not dispatch PostToolUse for the tool (trace: $(cat "$HQ_GROK_ADAPTER_TRACE" 2>/dev/null))" >&2; FAIL=$((FAIL + 1));
}
grep -Fxq 'runners link _deliver --event PostToolUse' "$GROK_LANES_CALLS" || {
  echo "FAIL: Grok did not route PostToolUse through hq runners link _deliver (calls: $(cat "$GROK_LANES_CALLS" 2>/dev/null); stderr: $ADAPTER_ERR)" >&2; FAIL=$((FAIL + 1));
}

export GROK_LANES_OUTPUT='{"decision":"block","reason":"Grok linked Stop block"}'
run_adapter '{"hookEventName":"Stop","reason":"end_turn","stopHookActive":true,"cwd":"'"$ROOT"'","sessionId":"'"$LANE_SID"'"}'
assert_exit "$ADAPTER_ST" 0 "linked-session Stop exit 0"
assert_contains "$ADAPTER_OUT" '"decision":"block"' "linked-session Stop block is emitted"
assert_contains "$ADAPTER_OUT" 'Grok linked Stop block' "linked-session Stop reason is preserved"
grep -Fxq 'Stop ANY' "$HQ_GROK_ADAPTER_TRACE" || {
  echo "FAIL: Grok did not dispatch Stop (trace: $(cat "$HQ_GROK_ADAPTER_TRACE" 2>/dev/null))" >&2; FAIL=$((FAIL + 1));
}
grep -Fxq 'runners link _deliver --event Stop' "$GROK_LANES_CALLS" || {
  echo "FAIL: Grok did not route Stop through hq runners link _deliver (calls: $(cat "$GROK_LANES_CALLS" 2>/dev/null); stderr: $ADAPTER_ERR)" >&2; FAIL=$((FAIL + 1));
}
jq -e '.stop_hook_active == true' "$GROK_LANES_INPUT" >/dev/null || {
  echo "FAIL: linked-session Stop payload lost Grok's stopHookActive value" >&2; FAIL=$((FAIL + 1));
}
rm -f "$ROOT/workspace/lanes-links/by-session/$LANE_SID"
rm -rf "$LANE_TMP"
unset GROK_LANES_CALLS GROK_LANES_INPUT GROK_LANES_OUTPUT
unset HQ_GROK_ADAPTER_TRACE HQAD_PATH_AUGMENTED HQ_ROOT CLAUDE_PROJECT_DIR HQ_HOOK_PROFILE HQ_DISABLED_HOOKS
}

# Each group below runs in its own subshell, so the exports and PATH changes a
# group makes never reach another group. Groups are independent: every one
# uses its own session ids, stamps and temp dirs. The bridge cases (6, 7 and
# the bridge debounce case) share one group and run in order, because the
# debounce case removes and then reads the newest bridge-<ppid> stamp.
start_group case_pretool_guards
start_group case_session_start
start_group case_session_start_skill_catalog
start_group case_bridge_fallback case_bridge_debounce
start_group case_list_dir_glob
start_group case_adapter_debounce case_bridge_timeout_ceiling
start_group case_timeout_guard
start_group case_stop_observe
start_group case_subagent_pretool
start_group case_dev4034_subagent_start
start_group case_dev4034_session_start
start_group case_bridge_registers
start_group case_linked_session
finish_groups

# Leave the checkout clean: remove the runtime hook-state dir if the test emptied
# it (it is also gitignored, so residue never dirties a checkout regardless).
rmdir "$STATE_DIR" 2>/dev/null || true

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
