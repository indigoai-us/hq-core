#!/usr/bin/env bash
# hq-core: public
# master-hook-completion-marker-leak.test.sh — master-hook.sh leaves no
# per-child completion marker (<invocation>.<n>.done) in
# workspace/.hook-timeout-completions once a dispatch finishes.
#
# The original leak came from the hq-hook engine bridge: a bridged hook that
# got no verdict took a second marker for the bash fallback and never queued
# the first for removal. master-hook no longer calls the engine for registry
# hooks (hq-cli removed `hq-hook bridge` and `bridge-plan`), so this test also
# checks that an installed engine with a port flag on is never started and
# that every hook runs on bash. The age-based sweep only removes markers older
# than an hour, so until then each leaked file adds to the directory that
# every event globs.
#
# Sections:
#   [a] sequential, no engine: no marker left
#   [b] sequential, engine installed, port flag on and a plan present: the
#       engine is never started, both bash hooks run, no marker left, also
#       after ten more events
#   [c] parallel (bash 5.1 or later), same setup: same result
#   [d] a bridge plan inherited from the parent process does not reach hooks
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
MASTER="$ROOT/.claude/hooks/master-hook.sh"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq unavailable" >&2; exit 0; }
command -v perl >/dev/null 2>&1 || { echo "SKIP: perl unavailable" >&2; exit 0; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/mh-marker-leak.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
TMP="$(cd "$TMP" && pwd -P)"
FIX="$TMP/hq"
FAKE_HOME="$TMP/home"
CACHE="$FAKE_HOME/.cache"
ENGINE="$TMP/engine"
STUB="$ENGINE/hq-hook"
PLAN="$ENGINE/plan.txt"
COMP="$FIX/workspace/.hook-timeout-completions"
HOOK_ID="fixture-port"
PLAIN_ID="fixture-plain"
# The interpreter under test is pinned: HQ_TEST_BASH when set, else /bin/bash
# (what settings.json resolves on macOS), else the first bash on PATH.
TEST_BASH="${HQ_TEST_BASH:-/bin/bash}"
[ -x "$TEST_BASH" ] || TEST_BASH="$(command -v bash)"
echo "interpreter under test: $TEST_BASH ($("$TEST_BASH" -c 'echo "$BASH_VERSION"'))"
# Parallel dispatch needs bash 5.1 or later. Use the pinned interpreter when it qualifies, else the
# first bash on PATH that does.
is_bash51() { "$1" -c '[ "${BASH_VERSINFO[0]}" -gt 5 ] || { [ "${BASH_VERSINFO[0]}" -eq 5 ] && [ "${BASH_VERSINFO[1]}" -ge 1 ]; }' 2>/dev/null; }
BASH51=""
if is_bash51 "$TEST_BASH"; then
  BASH51="$TEST_BASH"
elif command -v bash >/dev/null 2>&1 && is_bash51 "$(command -v bash)"; then
  BASH51="$(command -v bash)"
fi
mkdir -p "$FAKE_HOME" "$CACHE/hq/flags" "$ENGINE"

mkdir -p "$FIX/.claude/hooks" "$FIX/core/scripts/lib" "$FIX/workspace/orchestrator"
cp "$MASTER" "$FIX/.claude/hooks/master-hook.sh"
for f in hook-timeout-probe.sh hook-timeout-watchdog.sh hook-gate.sh; do
  cp "$ROOT/.claude/hooks/$f" "$FIX/.claude/hooks/"
done
cp "$ROOT/core/scripts/lib/hook-adapter-core.sh" "$ROOT/core/scripts/lib/trigger-fact-text.awk" "$FIX/core/scripts/lib/"
[ ! -f "$ROOT/core/scripts/lib/perl-child-locale.sh" ] \
  || cp "$ROOT/core/scripts/lib/perl-child-locale.sh" "$FIX/core/scripts/lib/"
cp "$ROOT/core/scripts/resolve-hq-root.sh" "$FIX/core/scripts/"
printf 'hqVersion: "15.0.131"\n' > "$FIX/core/core.yaml"
for id in "$HOOK_ID" "$PLAIN_ID"; do
  cat > "$FIX/.claude/hooks/$id.sh" <<HOOK
#!/usr/bin/env bash
cat >/dev/null
here="\$(cd "\$(dirname "\$0")" && pwd)"
printf '$id\n' >> "\$here/ran.log"
printf '$id plan=%s bin=%s\n' "\${HQ_HOOK_BRIDGE_PLAN-unset}" "\${HQ_HOOK_BRIDGE_BIN-unset}" >> "\$here/env.log"
exit 0
HOOK
  chmod +x "$FIX/.claude/hooks/$id.sh"
done
jq -nc --arg id "$HOOK_ID" --arg s ".claude/hooks/$HOOK_ID.sh" \
  --arg pid "$PLAIN_ID" --arg ps ".claude/hooks/$PLAIN_ID.sh" '
  {hooks: {PreToolUse: [{matcher: "Bash", hooks: [
    {id: $id, script: $s, timeout: 7, gated: false, runner: "exec", args: ["PreToolUse"]},
    {id: $pid, script: $ps, timeout: 7, gated: false, runner: "exec", args: ["PreToolUse"]}
  ]}]}}' > "$FIX/.claude/hooks/hook-registry.json"

# Stub hq-hook as an older engine would answer: every start is logged;
# bridge-plan prints plan.txt and bridge prints a verdict. master-hook must
# start it for none of them.
cat > "$STUB" <<'STUB'
#!/usr/bin/env bash
here="$(cd "$(dirname "$0")" && pwd)"
printf '%s\n' "${1:-}" >> "$here/calls.log"
case "${1:-}" in
  bridge-plan)
    [ ! -f "$here/plan.txt" ] || cat "$here/plan.txt"
    exit 0
    ;;
  bridge)
    cat >/dev/null
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"bridged"}}\n'
    exit 0
    ;;
esac
exit 2
STUB
chmod +x "$STUB"
printf '%s\n' '{"flags":{"hook-engine-port-fixture-port":"on","hq-anywhere-runtime":false}}' \
  > "$CACHE/hq/flags/snapshot-cmp_123456.json"
printf '%s\t%s\n' "$HOOK_ID" on > "$PLAN"

PAYLOAD="$(jq -nc --arg d "$FIX" '{session_id:"marker-leak",hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$d,tool_input:{command:"echo hi"}}')"

# run [ENV=VALUE ...] -> RC. RUN_BASH picks the interpreter.
RUN_BASH="$TEST_BASH"
run() {
  RC=0
  printf '%s' "$PAYLOAD" | (cd "$FIX" && env HOME="$FAKE_HOME" XDG_CACHE_HOME="$CACHE" \
    HQ_HOOK_PROFILE=standard CLAUDE_PROJECT_DIR="$FIX" HQ_ROOT="$FIX" \
    HQ_HOOK_DEDUPE=0 HQ_HOOK_TIMEOUT_SENTRY=0 HQ_FLAGS_API_URL= HQ_COMPANY_UID= \
    HQ_REPLAY_RECORDER=off "$@" "$RUN_BASH" "$FIX/.claude/hooks/master-hook.sh" PreToolUse) \
    >"$TMP/out" 2>"$TMP/err" || RC=$?
}
reset_logs() { rm -f "$ENGINE/calls.log" "$FIX/.claude/hooks/ran.log" "$FIX/.claude/hooks/env.log"; }
ran() { # <id>: times the bash hook ran
  [ -f "$FIX/.claude/hooks/ran.log" ] || { echo 0; return; }
  grep -c "^$1\$" "$FIX/.claude/hooks/ran.log" || true
}
# Times the stub was started for bridge-plan or bridge. The replay recorder
# (`hq-hook record`, off in run above) is a separate engine use.
engine_starts() {
  [ -f "$ENGINE/calls.log" ] || { echo 0; return; }
  grep -cE '^bridge(-plan)?$' "$ENGINE/calls.log" || true
}
# Markers and parallel result files in the completions directory.
left_names() {
  [ -d "$COMP" ] || return 0
  find "$COMP" -maxdepth 1 -type f \( -name '*.done' -o -name '*.done.fb' -o -name '*.par.*' \) 2>/dev/null \
    | sed 's|.*/||' | sort
}
left_count() { left_names | grep -c . || true; }
no_markers() { # <label>
  local n
  n="$(left_count)"
  [ "$n" = "0" ] && ok "$1: no marker left in .hook-timeout-completions" \
    || bad "$1: $n file(s) left: $(left_names | head -n 5 | tr '\n' ' ')"
  # Start the next section clean, so one leak is reported once.
  [ "$n" = "0" ] || find "$COMP" -maxdepth 1 -type f \( -name '*.done' -o -name '*.done.fb' -o -name '*.par.*' \) \
    -exec rm -f {} + 2>/dev/null
}

echo "[a] sequential, no engine"
reset_logs
run
[ "$RC" = "0" ] && [ "$(ran "$HOOK_ID")" = "1" ] && [ "$(ran "$PLAIN_ID")" = "1" ] \
  && ok "both hooks ran (rc 0)" || bad "rc=$RC ran=$(ran "$HOOK_ID")/$(ran "$PLAIN_ID") err=$(head -c 300 "$TMP/err")"
[ -d "$COMP" ] && ok "completions directory is in use" \
  || bad "no completions directory: this host has no timeout runner, so the fixture is not exercising markers"
no_markers "[a]"

echo "[b] sequential, engine installed with a port flag on and a plan"
reset_logs
run HQ_HOOK_ENGINE_BIN="$STUB"
[ "$RC" = "0" ] && [ "$(engine_starts)" = "0" ] && [ "$(ran "$HOOK_ID")" = "1" ] && [ "$(ran "$PLAIN_ID")" = "1" ] \
  && ok "engine never started; both bash hooks ran" \
  || bad "rc=$RC engine=$(engine_starts) bash=$(ran "$HOOK_ID")/$(ran "$PLAIN_ID") err=$(head -c 300 "$TMP/err")"
no_markers "[b]"
# Ten such events in a row, as on a machine with an older engine installed.
for _ in 1 2 3 4 5 6 7 8 9 10; do run HQ_HOOK_ENGINE_BIN="$STUB"; done
[ "$(engine_starts)" = "0" ] && ok "[b] engine never started in ten more events" \
  || bad "[b] engine started $(engine_starts) time(s): $(tr '\n' ' ' < "$ENGINE/calls.log")"
no_markers "[b] after ten more events"

echo "[c] parallel, engine installed with a port flag on and a plan"
if [ -n "$BASH51" ]; then
  reset_logs
  RUN_BASH="$BASH51"
  run HQ_HOOK_ENGINE_BIN="$STUB" HQ_HOOK_PARALLEL=1
  RUN_BASH="$TEST_BASH"
  [ "$RC" = "0" ] && [ "$(engine_starts)" = "0" ] && [ "$(ran "$HOOK_ID")" = "1" ] && [ "$(ran "$PLAIN_ID")" = "1" ] \
    && ok "engine never started; both bash hooks ran ($BASH51)" \
    || bad "rc=$RC engine=$(engine_starts) bash=$(ran "$HOOK_ID")/$(ran "$PLAIN_ID") err=$(head -c 300 "$TMP/err")"
  no_markers "[c]"
else
  echo "note: no bash 5.1 or later on this host; parallel dispatch stays sequential there, covered by [b]"
fi

echo "[d] a bridge plan inherited from the parent process does not reach hooks"
reset_logs
run HQ_HOOK_ENGINE_BIN="$STUB" HQ_HOOK_BRIDGE_PLAN="$(printf '%s\t%s' derive-trigger-facts on)" HQ_HOOK_BRIDGE_BIN="$STUB"
if [ "$RC" = "0" ] && [ "$(ran "$PLAIN_ID")" = "1" ] \
  && grep -qx "$PLAIN_ID plan=unset bin=unset" "$FIX/.claude/hooks/env.log" 2>/dev/null; then
  ok "hooks see neither HQ_HOOK_BRIDGE_PLAN nor HQ_HOOK_BRIDGE_BIN"
else
  bad "rc=$RC env=$(tr '\n' ' ' < "$FIX/.claude/hooks/env.log" 2>/dev/null) err=$(head -c 300 "$TMP/err")"
fi
[ "$(engine_starts)" = "0" ] && ok "[d] engine never started" || bad "[d] engine started $(engine_starts) time(s)"
no_markers "[d]"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
