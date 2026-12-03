#!/usr/bin/env bash
# Regression: HQ hook entry points must neutralize BASH_ENV so child bash
# processes on the hook path do not source the host profile.
#
# Hosts like Claude Code export BASH_ENV to a user profile. Each non-interactive
# bash then sources that file before running (nvm in the profile is ~1-11s). The
# hook path spawns many of those (master-hook, hook-gate per hook, the Grok
# adapter, the Grok user bridge, the Codex adapter). Measured 2026-09-21 macOS:
# adapter 18-32s, bridge 28s, master-hook 4.5s; with BASH_ENV=/dev/null: 4.0s / 3.5s.
#
# Bash sources $BASH_ENV before any line of the invoked script, so the entry
# process itself cannot prevent its own load. The poison below records only
# *child* loads (the hook path the fix targets). After neutralize, that log
# stays empty and the hook still returns its normal allow/deny output.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
MASTER="$ROOT/.claude/hooks/master-hook.sh"
GATE="$ROOT/.claude/hooks/hook-gate.sh"
ADAPTER="$ROOT/.grok/hooks/hq-grok-hook-adapter.sh"
BRIDGE="$ROOT/.grok/hooks/hq-grok-user-bridge.sh"
# The Codex adapter is not restored with the bash dispatcher yet; test the retired fixture copy.
CODEX="$ROOT/core/scripts/tests/fixtures/us027-retired/.codex/hooks/hq-codex-hook-adapter.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "  ok: $*"; }

[ -f "$MASTER" ] || fail "missing $MASTER"
[ -f "$GATE" ] || fail "missing $GATE"
[ -f "$ADAPTER" ] || fail "missing $ADAPTER"
[ -f "$BRIDGE" ] || fail "missing $BRIDGE"
[ -f "$CODEX" ] || fail "missing $CODEX"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq required"; exit 0; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
LOG="$TMP/bash-env-loads.log"
POISON="$TMP/poison-profile.sh"
PROBE="$TMP/probe-hook.sh"
: > "$LOG"

# Child-only marker: the first bash to source this file is the entry process
# (unavoidable). It exports a sentinel so every nested bash that sources us
# appends to the log. Neutralized children inherit BASH_ENV=/dev/null and
# never reach this file.
cat > "$POISON" <<'EOF'
if [ -n "${_HQ_BASH_ENV_CHILD:-}" ]; then
  [ -n "${HQ_BASH_ENV_MARKER_LOG:-}" ] && printf 'LOADED\n' >> "$HQ_BASH_ENV_MARKER_LOG"
else
  export _HQ_BASH_ENV_CHILD=1
fi
EOF

cat > "$PROBE" <<'EOF'
#!/bin/bash
cat >/dev/null
exit 0
EOF
chmod +x "$PROBE"

cd "$ROOT"

READ_CLAUDE="$(jq -nc --arg p "$ROOT/README.md" --arg cwd "$ROOT" \
  '{session_id:"bash-env-neutralize",hook_event_name:"PreToolUse",tool_name:"Read",cwd:$cwd,tool_input:{file_path:$p}}')"
READ_GROK="$(jq -nc --arg p "$ROOT/README.md" --arg cwd "$ROOT" \
  '{session_id:"bash-env-neutralize",hookEventName:"PreToolUse",toolName:"read_file",cwd:$cwd,toolInput:{file_path:$p}}')"

run_entry() {
  local out="$1" err="$2" script="$3"
  shift 3
  : > "$LOG"
  set +e
  printf '%s' "$PAYLOAD" | env \
    BASH_ENV="$POISON" \
    HQ_BASH_ENV_MARKER_LOG="$LOG" \
    HQ_ALLOW_HQ_WORKTREE=1 \
    HQ_HOOK_TIMEOUT_SENTRY=0 \
    CLAUDE_PROJECT_DIR="$ROOT" \
    HQ_ROOT="$ROOT" \
    bash "$script" "$@" >"$out" 2>"$err"
  RC=$?
  set -e
}

assert_no_child_profile_load() {
  local label="$1"
  if [ -s "$LOG" ]; then
    fail "$label: BASH_ENV child loads were recorded (hook path sourced the profile): $(tr '\n' ' ' < "$LOG")"
  fi
  pass "$label: no child BASH_ENV profile load"
}

echo "[1] master-hook.sh PreToolUse Read does not source BASH_ENV on child bash"
PAYLOAD="$READ_CLAUDE"
run_entry "$TMP/master.out" "$TMP/master.err" "$MASTER" PreToolUse
[ "$RC" -eq 0 ] || fail "master-hook.sh expected allow exit 0, got $RC stderr=$(cat "$TMP/master.err")"
assert_no_child_profile_load "master-hook.sh"

echo "[2] hook-gate.sh allow path does not source BASH_ENV on child bash"
PAYLOAD='{}'
run_entry "$TMP/gate.out" "$TMP/gate.err" "$GATE" detect-secrets "$PROBE"
[ "$RC" -eq 0 ] || fail "hook-gate.sh expected delegated exit 0, got $RC stderr=$(cat "$TMP/gate.err")"
assert_no_child_profile_load "hook-gate.sh"

echo "[3] grok adapter PreToolUse read_file does not source BASH_ENV on child bash"
PAYLOAD="$READ_GROK"
run_entry "$TMP/adapter.out" "$TMP/adapter.err" "$ADAPTER"
[ "$RC" -eq 0 ] || fail "hq-grok-hook-adapter.sh expected allow exit 0, got $RC stderr=$(cat "$TMP/adapter.err")"
grep -q '"decision":"allow"' "$TMP/adapter.out" \
  || fail "hq-grok-hook-adapter.sh expected allow JSON, got stdout=$(cat "$TMP/adapter.out")"
assert_no_child_profile_load "hq-grok-hook-adapter.sh"

echo "[4] grok user bridge PreToolUse read_file does not source BASH_ENV on child bash"
PAYLOAD="$READ_GROK"
run_entry "$TMP/bridge.out" "$TMP/bridge.err" "$BRIDGE"
[ "$RC" -eq 0 ] || fail "hq-grok-user-bridge.sh expected allow exit 0, got $RC stderr=$(cat "$TMP/bridge.err")"
grep -q '"decision":"allow"' "$TMP/bridge.out" \
  || fail "hq-grok-user-bridge.sh expected allow JSON, got stdout=$(cat "$TMP/bridge.out")"
assert_no_child_profile_load "hq-grok-user-bridge.sh"

echo "[5] Codex adapter PreToolUse Read does not source BASH_ENV on dispatched gates"
PAYLOAD="$READ_CLAUDE"
run_entry "$TMP/codex.out" "$TMP/codex.err" "$CODEX"
[ "$RC" -eq 0 ] || fail "hq-codex-hook-adapter.sh expected allow exit 0, got $RC stderr=$(cat "$TMP/codex.err")"
assert_no_child_profile_load "hq-codex-hook-adapter.sh"

# [6] guards the OTHER half of the fix. Tests 1-5 prove the entry scripts do not
# leak the profile to their children, but they invoke those scripts directly, so
# they can never observe how Grok itself spawns them. A script's own bash sources
# the startup profile before line 1, so the only way to spare the entry process
# is the `env` map in the registration JSON, which Grok applies at spawn.
# Deleting or misspelling one of those maps would leave tests 1-5 green while
# quietly restoring ~1.5-2s of profile load per hook process.
echo "[6] grok registrations neutralize BASH_ENV at spawn for every command handler"
REG_GROK="$ROOT/.grok/hooks/hq-grok.json"
REG_BRIDGE="$ROOT/.grok/hooks/hq-grok-user-bridge.json"
for reg in "$REG_GROK" "$REG_BRIDGE"; do
  [ -f "$reg" ] || fail "missing registration $reg"
  bad="$(jq -r '
    [ .hooks
      | to_entries[]
      | .key as $event
      | .value[]?
      | .hooks[]?
      | select(.type == "command")
      | select((.env.BASH_ENV // "") != "/dev/null")
      | "\($event): \(.command)"
    ] | .[]' "$reg")" || fail "$reg: not valid JSON"
  if [ -n "$bad" ]; then
    fail "$(basename "$reg"): command handler(s) missing spawn-time neutralization: $(printf '%s' "$bad" | tr '\n' ';')"
  fi
  n="$(jq '[ .hooks | to_entries[] | .value[]? | .hooks[]? | select(.type == "command") ] | length' "$reg")"
  [ "${n:-0}" -gt 0 ] || fail "$(basename "$reg"): no command handlers found -- registration shape changed"
  pass "$(basename "$reg"): $n command handler(s) neutralized at spawn"
done

# [7] Claude's SessionStart settings command must neutralize the entry Bash
# before it starts. The master-hook export at line 5 is too late to avoid the
# entry Bash sourcing BASH_ENV. Run the shipped command against a hermetic stub
# and assert the inherited profile was never sourced while the hook still ran.
echo "[7] Claude SessionStart clears BASH_ENV before starting master-hook"
SESSION_START_COMMAND="$(jq -er '
  [.hooks.SessionStart[]?.hooks[]? | select(.type == "command") | .command][0] // empty
' "$ROOT/.claude/settings.json")" || fail "cannot read SessionStart command from settings.json"
[ -n "$SESSION_START_COMMAND" ] || fail "settings.json has no SessionStart command"
SESSION_START_FIXTURE="$TMP/sessionstart-entry"
mkdir -p "$SESSION_START_FIXTURE/.claude/hooks"
cat > "$SESSION_START_FIXTURE/.claude/hooks/master-hook.sh" <<'EOF'
#!/usr/bin/env bash
export BASH_ENV=/dev/null
printf 'sessionstart:%s\n' "${1:-}"
EOF
chmod +x "$SESSION_START_FIXTURE/.claude/hooks/master-hook.sh"
ENTRY_POISON="$TMP/entry-poison.sh"
ENTRY_LOG="$TMP/entry-profile-loads.log"
cat > "$ENTRY_POISON" <<'EOF'
[ -n "${HQ_BASH_ENV_ENTRY_LOG:-}" ] && printf 'LOADED\n' >> "$HQ_BASH_ENV_ENTRY_LOG"
EOF
: > "$ENTRY_LOG"
set +e
SESSION_START_OUTPUT="$(env BASH_ENV=/dev/null \
  SESSION_START_COMMAND="$SESSION_START_COMMAND" \
  SESSION_START_ROOT="$SESSION_START_FIXTURE" \
  ENTRY_POISON="$ENTRY_POISON" \
  HQ_BASH_ENV_ENTRY_LOG="$ENTRY_LOG" \
  bash -c '
    export CLAUDE_PROJECT_DIR="$SESSION_START_ROOT"
    export BASH_ENV="$ENTRY_POISON"
    eval "$SESSION_START_COMMAND"
  '
)"
SESSION_START_RC=$?
set -e
[ "$SESSION_START_RC" -eq 0 ] || fail "SessionStart command failed with rc=$SESSION_START_RC output=$SESSION_START_OUTPUT"
[ "$SESSION_START_OUTPUT" = "sessionstart:SessionStart" ] \
  || fail "SessionStart command did not reach master-hook: $SESSION_START_OUTPUT"
[ ! -s "$ENTRY_LOG" ] \
  || fail "SessionStart entry Bash sourced BASH_ENV before master-hook: $(tr '\n' ' ' < "$ENTRY_LOG")"
case "$SESSION_START_COMMAND" in
  "env BASH_ENV=/dev/null bash "*) pass "SessionStart disables BASH_ENV before entry Bash and still dispatches" ;;
  *) fail "SessionStart command does not disable BASH_ENV before entry Bash" ;;
esac

echo "hooks-bash-env-neutralize: ok"
