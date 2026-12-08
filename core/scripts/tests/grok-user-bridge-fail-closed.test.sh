#!/usr/bin/env bash
# Requires host jq for JSON event-inference sections (skips jq-dependent checks when jq is absent).
# Verify .grok/hooks/hq-grok-user-bridge.sh fail-closed posture (aligned with hq-cli#4672):
# - Outside HQ tree -> exit 0
# - Live adapter present -> dispatches to it
# - Missing adapter + missing hq-hook -> exit 2 on guard/spoofed payloads and on unreadable
#   payloads whose raw text names a tool ("tool", a string starting "pre, or a \u escape);
#   exit 0 on lifecycle, on unreadable payloads without those markers, and on any unreadable
#   payload when GROK_HOOK_EVENT declares a lifecycle event
# - Missing adapter + hq-hook present -> dispatches with --in-hq-tree, preserves lifecycle exit 2,
#   maps crashes/timeouts (124/139/142) to 0 on lifecycle and 2 on guard.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
BRIDGE="$ROOT/.grok/hooks/hq-grok-user-bridge.sh"

PASS=0; FAIL=0; SKIP=0
ok() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL: $1 — $2"; }
skip() { SKIP=$((SKIP + 1)); echo "  SKIP: $1"; }

HAS_JQ=0
if command -v jq >/dev/null 2>&1; then
  HAS_JQ=1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

run_bridge() {
  local cwd="$1" home_dir="$2" grok_ev="$3" payload="$4" path_val="${5:-$PATH}" fake_exit="${6:-}"
  set +e
  (
    cd "$cwd"
    env -i HOME="$home_dir" PATH="$path_val" \
      GROK_WORKSPACE_ROOT="" CLAUDE_PROJECT_DIR="" \
      GROK_HOOK_EVENT="$grok_ev" \
      FAKE_HOOK_EXIT="$fake_exit" \
      /bin/bash "$BRIDGE" <<< "$payload"
  ) >"$TMP/last.out" 2>"$TMP/last.err"
  LAST_RC=$?
  set -e
}

# 1. Outside HQ tree -> exit 0
OUTSIDE="$TMP/outside"
EMPTY_HOME="$TMP/empty_home"
mkdir -p "$OUTSIDE" "$EMPTY_HOME"
run_bridge "$OUTSIDE" "$EMPTY_HOME" "" '{"hookEventName":"PreToolUse","tool_name":"Bash"}'
[ "$LAST_RC" -eq 0 ] && ok "outside HQ tree exits 0" || bad "outside HQ tree" "expected 0, got $LAST_RC"

# 2. Live adapter present -> dispatches to it
LIVE_HQ="$TMP/live_hq"
mkdir -p "$LIVE_HQ/core" "$LIVE_HQ/companies" "$LIVE_HQ/.grok/hooks"
touch "$LIVE_HQ/core/core.yaml" "$LIVE_HQ/companies/manifest.yaml"
cat <<'ADAPTER' > "$LIVE_HQ/.grok/hooks/hq-grok-hook-adapter.sh"
#!/bin/bash
echo "LIVE_ADAPTER_RAN"
exit 0
ADAPTER
chmod +x "$LIVE_HQ/.grok/hooks/hq-grok-hook-adapter.sh"
run_bridge "$LIVE_HQ" "$EMPTY_HOME" "" '{"hookEventName":"PreToolUse","tool_name":"Bash"}'
if [ "$LAST_RC" -eq 0 ] && grep -Fq "LIVE_ADAPTER_RAN" "$TMP/last.out"; then
  ok "live adapter present dispatches directly"
else
  bad "live adapter present" "rc=$LAST_RC out=$(cat "$TMP/last.out")"
fi

# 3. Missing adapter + missing hq-hook: guard / unknown / spoofed / garbled -> exit 2
NO_ADAPTER_HQ="$TMP/no_adapter_hq"
mkdir -p "$NO_ADAPTER_HQ/core" "$NO_ADAPTER_HQ/companies"
touch "$NO_ADAPTER_HQ/core/core.yaml" "$NO_ADAPTER_HQ/companies/manifest.yaml"

for case_spec in \
  'PreToolUse||{"hookEventName":"PreToolUse","tool_name":"Bash"}' \
  'pre_tool_use||{"hook_event_name":"pre_tool_use","tool_name":"Bash"}' \
  'tool_name only||{"tool_name":"Bash"}' \
  'tool_name cannot be downgraded by GROK_HOOK_EVENT=stop|stop|{"tool_name":"Bash"}' \
  'top-level .event=SessionStart ignored||{"event":"SessionStart","tool_name":"Bash"}' \
  'nested event spoof||{"tool_name":"Bash","tool_input":{"event":"SessionStart"}}' \
  'unquoted PreToolUse with no declared event||{"hookEventName":PreToolUse}' \
  'concatenated documents hiding an escaped tool key||{"hookEventName":"Stop"}{"\u0074ool_name":"Bash"}' \
  'unreadable payload with a string starting "pre||{"hookEventName":"prefix"'; do
  label="${case_spec%%|*}"
  rest="${case_spec#*|}"
  ev="${rest%%|*}"
  payload="${rest#*|}"
  run_bridge "$NO_ADAPTER_HQ" "$EMPTY_HOME" "$ev" "$payload"
  if [ "$LAST_RC" -eq 2 ]; then
    ok "missing adapter+engine guard fails closed: $label"
  else
    bad "missing adapter+engine guard ($label)" "expected 2, got $LAST_RC"
  fi
done

# 4. Missing adapter + missing hq-hook: lifecycle events -> exit 0 (requires host jq)
if [ "$HAS_JQ" -eq 1 ]; then
  for case_spec in \
    'SessionStart||{"hookEventName":"SessionStart"}' \
    'Stop||{"hookEventName":"Stop"}' \
    'stop||{"hook_event_name":"stop"}' \
    'SessionEnd||{"hookEventName":"SessionEnd"}' \
    'SubagentStop||{"hookEventName":"SubagentStop"}' \
    'PostToolUseFailure||{"hookEventName":"PostToolUseFailure","tool_name":"Bash"}' \
    'PermissionDenied||{"hookEventName":"PermissionDenied","tool_name":"Bash"}' \
    'PostCompact||{"hookEventName":"PostCompact"}' \
    'PostToolUse||{"hookEventName":"PostToolUse","tool_name":"Bash"}' \
    'UserPromptSubmit||{"hook_event_name":"user_prompt_submit"}' \
    'PreCompact||{"hook_event_name":"pre_compact"}' \
    'top-level .event=SessionStart alone carries no event||{"event":"SessionStart"}' \
    'empty object||{}' \
    'garbled non-JSON without tool markers||not-json{{{' \
    'unreadable compress is not a pre marker||{"hookEventName":"compress"' \
    'declared stop keeps an unreadable tool-like payload open|stop|{"hookEventName":PreToolUse}' \
    'GROK_HOOK_EVENT=stop on empty object|stop|{}'; do
    label="${case_spec%%|*}"
    rest="${case_spec#*|}"
    ev="${rest%%|*}"
    payload="${rest#*|}"
    run_bridge "$NO_ADAPTER_HQ" "$EMPTY_HOME" "$ev" "$payload"
    if [ "$LAST_RC" -eq 0 ]; then
      ok "missing adapter+engine lifecycle stays non-trapping: $label"
    else
      bad "missing adapter+engine lifecycle ($label)" "expected 0, got $LAST_RC"
    fi
  done
else
  skip "section 4 lifecycle JSON inference (host jq not installed)"
fi

# 5. Missing jq (restricted PATH without jq) still fails closed on tool payload / unknown
NOJQ_BIN="$TMP/nojq_bin"
mkdir -p "$NOJQ_BIN"
for tool in cat dirname pwd; do
  tp="$(command -v "$tool")"
  ln -sf "$tp" "$NOJQ_BIN/$tool"
done
run_bridge "$NO_ADAPTER_HQ" "$EMPTY_HOME" "" '{"tool_name":"Bash"}' "$NOJQ_BIN"
[ "$LAST_RC" -eq 2 ] && ok "missing jq fails closed on tool payload (exit 2)" || bad "missing jq tool payload" "expected 2, got $LAST_RC"

run_bridge "$NO_ADAPTER_HQ" "$EMPTY_HOME" "stop" '{"unknown":1}' "$NOJQ_BIN"
[ "$LAST_RC" -eq 0 ] && ok "missing jq keeps a declared lifecycle event open on an unknown payload (exit 0)" || bad "missing jq unknown payload" "expected 0, got $LAST_RC"

# 5b. No jq and no node: the raw-text rule applies unless a lifecycle event is declared.
for case_spec in \
  'escaped tool key, no declared event|2||{"\u0074ool_name":"Bash"}' \
  'unquoted PreToolUse, no declared event|2||{"hookEventName":PreToolUse}' \
  'string starting "pre, no declared event|2||{"hookEventName":"prefix"}' \
  'compress is not a pre marker|0||{"hookEventName":"compress"}' \
  'escaped tool key, declared stop|0|stop|{"\u0074ool_name":"Bash"}'; do
  label="${case_spec%%|*}"
  rest="${case_spec#*|}"
  want="${rest%%|*}"
  rest="${rest#*|}"
  ev="${rest%%|*}"
  payload="${rest#*|}"
  run_bridge "$NO_ADAPTER_HQ" "$EMPTY_HOME" "$ev" "$payload" "$NOJQ_BIN"
  if [ "$LAST_RC" -eq "$want" ]; then
    ok "missing jq and node: $label (exit $want)"
  else
    bad "missing jq and node ($label)" "expected $want, got $LAST_RC"
  fi
done

# 6. Missing adapter + hq-hook fallback present (runs under env -i; requires host jq for Stop JSON inference)
if [ "$HAS_JQ" -eq 1 ]; then
  FAKE_HOME="$TMP/fake_home"
  mkdir -p "$FAKE_HOME/.hq/bin/hq-hook/stable"
  ARGS_LOG="$TMP/hq_hook_args.log"
  cat <<HOOK > "$FAKE_HOME/.hq/bin/hq-hook/stable/hq-hook"
#!/bin/bash
printf '%s\n' "\$*" > "$ARGS_LOG"
exit "\${FAKE_HOOK_EXIT:-0}"
HOOK
  chmod +x "$FAKE_HOME/.hq/bin/hq-hook/stable/hq-hook"

  # 6a. Allow (0) + verifies --host grok PreToolUse --hq-root ... --in-hq-tree
  rm -f "$ARGS_LOG"
  run_bridge "$NO_ADAPTER_HQ" "$FAKE_HOME" "" '{"hookEventName":"PreToolUse","tool_name":"Bash"}' "$PATH" "0"
  if [ "$LAST_RC" -eq 0 ] && [ -f "$ARGS_LOG" ] && grep -Fq "run --host grok PreToolUse --hq-root" "$ARGS_LOG" && grep -Fq -- "--in-hq-tree" "$ARGS_LOG"; then
    ok "hq-hook fallback dispatches with --host grok PreToolUse --hq-root ... --in-hq-tree"
  else
    bad "hq-hook fallback dispatch" "rc=$LAST_RC args=$(cat "$ARGS_LOG" 2>/dev/null || true)"
  fi

  # 6b. Deliberate lifecycle exit 2 (e.g. Stop checkpoint gate) preserved AND proves engine actually ran
  rm -f "$ARGS_LOG"
  run_bridge "$NO_ADAPTER_HQ" "$FAKE_HOME" "" '{"hookEventName":"Stop"}' "$PATH" "2"
  if [ "$LAST_RC" -eq 2 ] && [ -f "$ARGS_LOG" ] && grep -Fq "run --host grok Stop --hq-root" "$ARGS_LOG"; then
    ok "hq-hook fallback preserves deliberate Stop exit 2 (engine ran)"
  else
    bad "Stop exit 2" "expected rc=2 + engine args, got rc=$LAST_RC args=$(cat "$ARGS_LOG" 2>/dev/null || true)"
  fi

  # 6c. Engine timeout/crash (124, 139, 142 SIGALRM) -> 0 on lifecycle (Stop), 2 on guard (PreToolUse)
  for code in 124 139 142; do
    rm -f "$ARGS_LOG"
    run_bridge "$NO_ADAPTER_HQ" "$FAKE_HOME" "" '{"hookEventName":"Stop"}' "$PATH" "$code"
    if [ "$LAST_RC" -eq 0 ] && [ -f "$ARGS_LOG" ] && grep -Fq "run --host grok Stop --hq-root" "$ARGS_LOG"; then
      ok "hq-hook fallback maps exit $code on Stop to 0"
    else
      bad "Stop exit $code" "expected rc=0 + engine args, got rc=$LAST_RC"
    fi

    rm -f "$ARGS_LOG"
    run_bridge "$NO_ADAPTER_HQ" "$FAKE_HOME" "" '{"hookEventName":"PreToolUse","tool_name":"Bash"}' "$PATH" "$code"
    if [ "$LAST_RC" -eq 2 ] && [ -f "$ARGS_LOG" ] && grep -Fq "run --host grok PreToolUse --hq-root" "$ARGS_LOG"; then
      ok "hq-hook fallback maps exit $code on PreToolUse to 2"
    else
      bad "PreToolUse exit $code" "expected rc=2 + engine args, got rc=$LAST_RC"
    fi
  done
else
  skip "section 6 hq-hook fallback dispatch (host jq not installed)"
fi

echo "Results: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" -eq 0 ]
