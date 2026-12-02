#!/usr/bin/env bash
# hq-core: public
# Post-US-027 regression test for the policy injector's fact-helper dispatch:
# the retired `hq-hook bridge` subcommand and legacy kill switches were removed
# in US-027, so `inject-policy-on-trigger.sh` always runs its shell helper
# directly and never launches any external `HQ_HOOK_BRIDGE_BIN`, even when
# legacy bridge env vars (`HQ_HOOK_BRIDGE_BIN`, `HQ_HOOK_BRIDGE_PLAN`) are set.
#
# Sections (covering live shell-helper behavior after bridge removal):
#   [a] default path: shell helper runs once and drives the reminder
#   [b] legacy bridge env vars (`on` or `shadow` plan) are ignored; shell helper runs
#   [c] PostToolUse runs the shell helper directly, never invoking a bridge binary
#   [d] large payload over the input-file limit uses the shell helper directly
#   [e] read-only hook-state directory still runs the shell helper directly
#   [f] Windows OSTYPE values (msys, cygwin, win32) run the shell helper directly
#   [g] no .policy-trigger-bridge temp files are left behind
set -uo pipefail

TEST_DIR="$(cd "${BASH_SOURCE[0]%/*}" && pwd)"
ROOT="$(cd "$TEST_DIR/../../.." && pwd)"
HOOK_SOURCE="${HQ_INJECT_POLICY_TEST_HOOK:-$ROOT/.claude/hooks/inject-policy-on-trigger.sh}"
[ -f "$HOOK_SOURCE" ] || { echo "FAIL: hook source is missing: $HOOK_SOURCE" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "inject-policy-fact-helper-engine-bridge: skipped (jq missing)"; exit 0; }

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/inject-policy-engine-bridge.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
TMP="$(cd "$TMP" && pwd -P)"
FIX="$TMP/hq"
FAKE_HOME="$TMP/home"
ENGINE_DIR="$TMP/engine"
ENGINE="$ENGINE_DIR/hq-hook"
ENGINE_LOG="$ENGINE_DIR/calls.log"
HELPER_LOG="$TMP/helper-calls.log"
mkdir -p "$FIX/.claude/hooks" "$FIX/core/scripts" "$FIX/core/policies" "$FIX/workspace" "$FAKE_HOME" "$ENGINE_DIR"

cp "$HOOK_SOURCE" "$FIX/.claude/hooks/inject-policy-on-trigger.sh"
for entry in "$ROOT"/core/scripts/*; do
  name="${entry##*/}"
  [ "$name" = "derive-trigger-facts.sh" ] && continue
  ln -s "$entry" "$FIX/core/scripts/$name"
done

cat > "$FIX/core/scripts/derive-trigger-facts.sh" <<HELPER
#!/usr/bin/env bash
payload="\$(cat)"
printf '%s hq_root=%s stdin=%s\n' "\$*" "\${HQ_ROOT:-unset}" "\${#payload}" >> "$HELPER_LOG"
if [ "\${2:-}" = "--with-assistant-intent" ]; then
  printf '%s\n%s\n' "always shellfact" "always"
else
  printf '%s\n' "always shellfact"
fi
HELPER
chmod +x "$FIX/core/scripts/derive-trigger-facts.sh"

for probe in shell engine; do
  cat > "$FIX/core/policies/$probe-probe.md" <<POLICY
---
id: $probe-probe
when: ${probe}fact
on: [UserPromptSubmit]
enforcement: soft
version: 1
---

## Rule

Fixture policy that fires on the $probe fact.
POLICY
done

cat > "$ENGINE" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$ENGINE_LOG"
exit 99
STUB
chmod +x "$ENGINE"

TAB="$(printf '\t')"
BIG_PROMPT="$(printf '%070000d' 0)"
SESSION=0
reset() {
  rm -f "$ENGINE_LOG" "$HELPER_LOG"
  chmod +x "$ENGINE"
}

run() {
  local payload
  SESSION=$((SESSION + 1))
  case "${RUN_EVENT:-UserPromptSubmit}" in
    PostToolUse) payload="$(jq -cn --arg cwd "$FIX" --arg sid "engine-bridge-$SESSION" \
      '{hook_event_name:"PostToolUse",session_id:$sid,tool_name:"Bash",tool_input:{command:"ls -la"},tool_response:{stdout:"total 0",stderr:"",interrupted:false},cwd:$cwd}')" ;;
    big) payload="$(jq -cn --arg cwd "$FIX" --arg sid "engine-bridge-$SESSION" --arg p "$BIG_PROMPT" \
      '{hook_event_name:"UserPromptSubmit",session_id:$sid,prompt:("hello there " + $p),cwd:$cwd}')" ;;
    *) payload="$(jq -cn --arg cwd "$FIX" --arg sid "engine-bridge-$SESSION" \
      '{hook_event_name:"UserPromptSubmit",session_id:$sid,prompt:"hello there",cwd:$cwd}')" ;;
  esac
  RC=0
  printf '%s' "$payload" | (cd "$FIX" && env -u HQ_HOOK_ENGINE -u HQ_HOOK_BRIDGE_PLAN -u HQ_HOOK_BRIDGE_BIN \
    -u BASH_ENV -u ENV -u HQ_POLICY_WORKER_DIR \
    HOME="$FAKE_HOME" XDG_STATE_HOME="$FAKE_HOME/.local/state" HQ_ROOT="$FIX" CLAUDE_PROJECT_DIR="$FIX" \
    HQ_HOOK_PROFILE=standard HQ_HOOK_TIMEOUT_SENTRY=0 HQ_POLICY_FACT_HELPER_DISABLE=1 \
    HQ_POLICY_COMPANY= HQ_COMPANY_SLUG= \
    "$@" bash "$FIX/.claude/hooks/inject-policy-on-trigger.sh") >"$TMP/out" 2>"$TMP/err" || RC=$?
}

plan_on() { printf 'derive-trigger-facts%son' "$TAB"; }
plan_shadow() { printf 'some-hook%son\nderive-trigger-facts%sshadow' "$TAB" "$TAB"; }
count() { [ -f "$1" ] && grep -c . "$1" || echo 0; }
out_has() { grep -qF "$1" "$TMP/out"; }

echo "[a] default path: shell helper only"
reset
run
[ "$RC" = "0" ] && ok "rc 0" || bad "rc=$RC err=$(head -c 300 "$TMP/err")"
[ "$(count "$ENGINE_LOG")" = "0" ] && ok "bridge binary never started" || bad "bridge ran: $(cat "$ENGINE_LOG")"
[ "$(count "$HELPER_LOG")" = "1" ] && ok "shell helper ran once" || bad "helper calls: $(count "$HELPER_LOG")"
out_has 'shell-probe' && ! out_has 'engine-probe' && ok "shell facts drove the reminder" \
  || bad "out=$(head -c 400 "$TMP/out")"

echo "[b] legacy bridge env vars are ignored (bridge removed in US-027)"
reset
run HQ_HOOK_BRIDGE_BIN="$ENGINE" HQ_HOOK_BRIDGE_PLAN="$(plan_on)"
[ "$RC" = "0" ] && [ "$(count "$ENGINE_LOG")" = "0" ] && [ "$(count "$HELPER_LOG")" = "1" ] \
  && out_has 'shell-probe' && ! out_has 'engine-probe' \
  && ok "legacy on plan ignored: shell helper answered" \
  || bad "legacy on plan: rc=$RC engine=$(count "$ENGINE_LOG") helper=$(count "$HELPER_LOG")"
reset
run HQ_HOOK_BRIDGE_BIN="$ENGINE" HQ_HOOK_BRIDGE_PLAN="$(plan_shadow)"
[ "$RC" = "0" ] && [ "$(count "$ENGINE_LOG")" = "0" ] && [ "$(count "$HELPER_LOG")" = "1" ] \
  && out_has 'shell-probe' && ! out_has 'engine-probe' \
  && ok "legacy shadow plan ignored: shell helper answered" \
  || bad "legacy shadow plan: rc=$RC engine=$(count "$ENGINE_LOG") helper=$(count "$HELPER_LOG")"

echo "[c] PostToolUse runs the shell helper directly"
reset
RUN_EVENT=PostToolUse run HQ_HOOK_BRIDGE_BIN="$ENGINE" HQ_HOOK_BRIDGE_PLAN="$(plan_on)"
[ "$RC" = "0" ] && [ "$(count "$ENGINE_LOG")" = "0" ] && [ "$(count "$HELPER_LOG")" -ge 1 ] \
  && ok "PostToolUse: shell helper ran, bridge never started" \
  || bad "PostToolUse: rc=$RC engine=$(count "$ENGINE_LOG") helper=$(count "$HELPER_LOG")"

echo "[d] large payload over the input-file limit uses the shell helper"
reset
RUN_EVENT=big run HQ_HOOK_BRIDGE_BIN="$ENGINE" HQ_HOOK_BRIDGE_PLAN="$(plan_on)"
[ "$RC" = "0" ] && [ "$(count "$ENGINE_LOG")" = "0" ] && [ "$(count "$HELPER_LOG")" = "1" ] \
  && ok "large payload: shell helper ran, bridge never started" \
  || bad "large payload: rc=$RC engine=$(count "$ENGINE_LOG") helper=$(count "$HELPER_LOG")"

echo "[e] read-only hook-state still runs the shell helper"
reset
STATE_DIR="$FIX/workspace/orchestrator/hook-state"
mkdir -p "$STATE_DIR"
chmod 555 "$STATE_DIR"
run HQ_HOOK_BRIDGE_BIN="$ENGINE" HQ_HOOK_BRIDGE_PLAN="$(plan_on)"
chmod 755 "$STATE_DIR"
[ "$RC" = "0" ] && [ "$(count "$ENGINE_LOG")" = "0" ] && [ "$(count "$HELPER_LOG")" -ge 1 ] && out_has 'shell-probe' \
  && ok "read-only hook-state: shell helper answered, bridge never started" \
  || bad "read-only hook-state: rc=$RC engine=$(count "$ENGINE_LOG") helper=$(count "$HELPER_LOG")"

echo "[f] Windows OSTYPE values run the shell helper directly"
for ostype in msys cygwin win32; do
  reset
  run OSTYPE="$ostype" HQ_HOOK_BRIDGE_BIN="$ENGINE" HQ_HOOK_BRIDGE_PLAN="$(plan_on)"
  [ "$RC" = "0" ] && [ ! -e "$ENGINE_LOG" ] && [ "$(count "$HELPER_LOG")" = "1" ] \
    && out_has 'shell-probe' && ! out_has 'engine-probe' \
    && ok "OSTYPE=$ostype: shell helper answered" \
    || bad "OSTYPE=$ostype: rc=$RC engine=$(cat "$ENGINE_LOG" 2>/dev/null) helper=$(count "$HELPER_LOG")"
done

echo "[g] no bridge output files are left behind"
leftover="$(find "$FIX/workspace" -name '.policy-trigger-bridge.*' | head -3)"
[ -z "$leftover" ] && ok "no .policy-trigger-bridge files left" || bad "left behind: $leftover"

if [ "$fail" -eq 0 ]; then
  echo "ALL PASS: inject-policy-fact-helper-engine-bridge ($pass)"
  exit 0
fi
echo "FAILURES: inject-policy-fact-helper-engine-bridge ($fail failed, $pass passed)" >&2
exit 1
