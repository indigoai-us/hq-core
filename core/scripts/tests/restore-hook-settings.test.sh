#!/usr/bin/env bash
# restore-hook-settings.test.sh — regression for feedback 2282 (updated for US-027).
#
# hq rescue can relocate hook wiring from settings.json into settings.local.json
# and leave empty event arrays. This suite pins the healer that restores canonical
# absolute-path hq-hook registrations and preserves the Stop waiter.
#
# Explicitly wired into .github/workflows/pr-checks.yml.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRIPT="$ROOT/core/scripts/restore-hook-settings.sh"
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "ok   [$1]"; }
fail() { FAIL=$((FAIL+1)); echo "FAIL [$1]: $2"; }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq required for this suite"; exit 0; }

make_broken() {
  local dir="$1"
  mkdir -p "$dir/.claude" "$dir/core/scripts"
  cp "$ROOT/core/scripts/hook-lib.sh" "$dir/core/scripts/hook-lib.sh"
  cat > "$dir/.claude/settings.json" <<'JSON'
{
  "model": "opus",
  "permissions": {"defaultMode": "auto", "deny": ["EnterWorktree"]},
  "env": {"PATH": "/machine/bin:/usr/bin", "MAX_THINKING_TOKENS": "31999"},
  "hooks": {
    "SessionStart": [],
    "PreToolUse": [],
    "PostToolUse": [],
    "PreCompact": [],
    "Stop": [],
    "UserPromptSubmit": [],
    "Notification": [],
    "SubagentStop": [],
    "SessionEnd": []
  }
}
JSON
  cat > "$dir/.claude/settings.local.json" <<'JSON'
{
  "permissions": {"allow": ["Bash(git:*)"]},
  "env": {"HQ_FOO": "1"},
  "hooks": {
    "SessionStart": [{"hooks": [{"type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR/.claude/hooks/master-hook.sh\" SessionStart", "timeout": 300}]}],
    "PreToolUse": [
      {"hooks": [{"type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR/.claude/hooks/master-hook.sh\" PreToolUse", "timeout": 300}]},
      {"hooks": [{"type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR/.claude/hooks/detect-secrets.sh\"", "timeout": 5}]}
    ]
  }
}
JSON
}

has_exec_hq_hook() {
  jq -e --arg e "$2" '
    [.hooks[$e][]?.hooks[]?
      | select(.type == "command"
               and (.command | type == "string")
               and (.command | test("[\\\\/]\\.hq[\\\\/]+bin[\\\\/]+hq-hook[\\\\/]+"))
               and (.args | type == "array")
               and (.args[0:4] == ["run","--host","claude",$e])
               and (.args[4] == "--hq-root")
               and ((.args[5] | type == "string") and (.args[5] | length > 0)))] | length == 1
  ' "$1/.claude/settings.json" >/dev/null
}

has_portable_hq_hook() {
  jq -e --arg e "$2" '
    [.hooks[$e][]?.hooks[]?
      | select(.type == "command"
               and (.command | type == "string")
               and ((.args // null) == null)
               and (.command | contains("$HOME/.hq/bin/hq-hook/stable/"))
               and (.command | contains("exit 2"))
               and (.command | contains("exec \"$h\" run --host claude " + $e + " --hq-root \"$CLAUDE_PROJECT_DIR\"")))] | length == 1
  ' "$1/.claude/settings.json" >/dev/null
}

for ENGINE in jq node; do
  if [ "$ENGINE" = node ] && ! command -v node >/dev/null 2>&1; then
    echo "skip [node engine: node not installed]"; continue
  fi
  TMP="$(mktemp -d)"

  # Case A: verified pinned engine on disk -> MUST write exact exec form (never portable).
  PIN_HOME="$TMP/pin-home"
  PIN_BIN="$TMP/pin-bin"
  PIN_ENGINE="$PIN_HOME/.hq/bin/hq-hook/1.2.3/hq-hook"
  if command -v cygpath >/dev/null 2>&1; then
    PIN_ENGINE="$PIN_HOME/.hq/bin/hq-hook/1.2.3/hq-hook.exe"
  fi
  mkdir -p "$(dirname "$PIN_ENGINE")" "$PIN_BIN"
  touch "$PIN_ENGINE"
  PIN_ENGINE_NATIVE="$PIN_ENGINE"
  if command -v cygpath >/dev/null 2>&1; then
    PIN_ENGINE_NATIVE="$(cygpath -w "$PIN_ENGINE")"
  fi
  cat > "$PIN_BIN/hq" <<STUB
#!/usr/bin/env bash
[ "\$*" = "core hook-engine-path --for-registration" ] || exit 1
printf '%s\n' "$PIN_ENGINE_NATIVE"
STUB
  chmod +x "$PIN_BIN/hq"

  T="$TMP/broken"; make_broken "$T"
  OUT="$(HOME="$PIN_HOME" USERPROFILE="$PIN_HOME" PATH="$PIN_BIN:$PATH" HQ_HOOK_ENGINE=$ENGINE bash "$SCRIPT" "$T")"
  if [[ "$OUT" == *"registered the pinned hook engine"* && "$OUT" == *"removed hooks key"* ]]; then
    ok "$ENGINE: reports pinned engine registration + local hooks removal"
  else
    fail "$ENGINE: reports pinned engine registration + local hooks removal" "$OUT"
  fi

  if has_exec_hq_hook "$T" SessionStart && has_exec_hq_hook "$T" PreToolUse \
     && ! has_portable_hq_hook "$T" SessionStart && ! has_portable_hq_hook "$T" PreToolUse; then
    ok "$ENGINE: verified engine writes exact exec-form SessionStart + PreToolUse entries"
  else
    fail "$ENGINE: verified engine writes exact exec-form SessionStart + PreToolUse entries" "$(jq -c '.hooks' "$T/.claude/settings.json")"
  fi
  BARE="$(jq -r '[.hooks[]?[]?.hooks[]? | select(.type == "command" and (.command == "hq-hook"))] | .[]' "$T/.claude/settings.json")"
  [ -z "$BARE" ] \
    && ok "$ENGINE: no bare hq-hook command written (absolute stable/pinned path only)" \
    || fail "$ENGINE: bare hq-hook command written" "$BARE"

  EMPTY=0
  for e in PostToolUse PreCompact Stop UserPromptSubmit Notification SubagentStart SubagentStop SessionEnd; do
    has_exec_hq_hook "$T" "$e" || EMPTY=1
  done
  [ "$EMPTY" -eq 0 ] && ok "$ENGINE: all ten events have exact exec-form hq-hook entries" \
    || fail "$ENGINE: all ten events have exact exec-form hq-hook entries" "$(jq -c '.hooks | keys' "$T/.claude/settings.json")"

  if jq -e '
    [.hooks.Stop[]?.hooks[]?
      | select(.type == "command"
               and (.command | type == "string")
               and (.command | contains("hq-monitor-session-hook.sh"))
               and (.command | endswith(" wait"))
               and .asyncRewake == true
               and .timeout == 86400)] | length == 1
  ' "$T/.claude/settings.json" >/dev/null; then
    ok "$ENGINE: Stop keeps the monitor waiter with asyncRewake and 86400 timeout"
  else
    fail "$ENGINE: Stop keeps the monitor waiter with asyncRewake and 86400 timeout" "$(jq -c '.hooks.Stop' "$T/.claude/settings.json")"
  fi
  has_exec_hq_hook "$T" Stop \
    && ok "$ENGINE: Stop still has exec-form hq-hook after waiter restore" \
    || fail "$ENGINE: Stop still has exec-form hq-hook after waiter restore" "$(jq -c '.hooks.Stop' "$T/.claude/settings.json")"

  # Case B: no verified engine (probe fails) -> MUST write exact portable form on POSIX,
  # or exact Windows stable exec form on Windows.
  NOPIN_HOME="$TMP/nopin-home"
  NOPIN_BIN="$TMP/nopin-bin"
  mkdir -p "$NOPIN_HOME" "$NOPIN_BIN"
  cat > "$NOPIN_BIN/hq" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
  chmod +x "$NOPIN_BIN/hq"
  F="$TMP/fallback"; make_broken "$F"
  HOME="$NOPIN_HOME" USERPROFILE="$NOPIN_HOME" PATH="$NOPIN_BIN:$PATH" HQ_HOOK_ENGINE=$ENGINE bash "$SCRIPT" "$F" >/dev/null
  FALLBACK_BAD=0
  for e in SessionStart PreToolUse PostToolUse PreCompact Stop UserPromptSubmit Notification SubagentStart SubagentStop SessionEnd; do
    if command -v cygpath >/dev/null 2>&1; then
      has_exec_hq_hook "$F" "$e" && ! has_portable_hq_hook "$F" "$e" || FALLBACK_BAD=1
    else
      has_portable_hq_hook "$F" "$e" && ! has_exec_hq_hook "$F" "$e" || FALLBACK_BAD=1
    fi
  done
  [ "$FALLBACK_BAD" -eq 0 ] \
    && ok "$ENGINE: absent engine writes exact fallback form for all ten events" \
    || fail "$ENGINE: absent engine writes exact fallback form for all ten events" "$(jq -c '.hooks.PreToolUse' "$F/.claude/settings.json")"

  # Running restore on shipped settings with a verified engine upgrades portable entries
  # to exact exec-form, preserves the Stop waiter, and is idempotent on the second pass.
  S="$TMP/shipped"; mkdir -p "$S/.claude" "$S/core/scripts"
  cp "$ROOT/core/scripts/hook-lib.sh" "$S/core/scripts/hook-lib.sh"
  cp "$ROOT/.claude/settings.json" "$S/.claude/settings.json"
  HOME="$PIN_HOME" USERPROFILE="$PIN_HOME" PATH="$PIN_BIN:$PATH" HQ_HOOK_ENGINE=$ENGINE bash "$SCRIPT" "$S" >/dev/null
  OUT_SHIPPED="$(HOME="$PIN_HOME" USERPROFILE="$PIN_HOME" PATH="$PIN_BIN:$PATH" HQ_HOOK_ENGINE=$ENGINE bash "$SCRIPT" "$S")"
  if [ -z "$OUT_SHIPPED" ] \
     && has_exec_hq_hook "$S" PreToolUse && ! has_portable_hq_hook "$S" PreToolUse \
     && jq -e '
       [.hooks.Stop[]?.hooks[]?
         | select((.command | contains("hq-monitor-session-hook.sh"))
                  and (.command | endswith(" wait"))
                  and .asyncRewake == true
                  and .timeout == 86400)] | length == 1
     ' "$S/.claude/settings.json" >/dev/null; then
    ok "$ENGINE: restored shipped settings.json is idempotent and keeps the Stop waiter"
  else
    fail "$ENGINE: restored shipped settings.json is idempotent and keeps the Stop waiter" "out=$OUT_SHIPPED stop=$(jq -c '.hooks.Stop' "$S/.claude/settings.json")"
  fi

  [ "$(jq -r '.env.PATH' "$T/.claude/settings.json")" = "/machine/bin:/usr/bin" ] \
    && ok "$ENGINE: machine PATH preserved" \
    || fail "$ENGINE: machine PATH preserved" "$(jq -c '.env' "$T/.claude/settings.json")"
  [ "$(jq -r '.permissions.defaultMode' "$T/.claude/settings.json")" = "auto" ] \
    && ok "$ENGINE: defaultMode preserved (not rewritten)" \
    || fail "$ENGINE: defaultMode preserved (not rewritten)" "$(jq -c '.permissions' "$T/.claude/settings.json")"
  [ "$(jq -c '.permissions.deny' "$T/.claude/settings.json")" = '["EnterWorktree"]' ] \
    && ok "$ENGINE: other permissions preserved" \
    || fail "$ENGINE: other permissions preserved" "$(jq -c '.permissions' "$T/.claude/settings.json")"

  if jq -e 'has("hooks") | not' "$T/.claude/settings.local.json" >/dev/null \
     && [ "$(jq -r '.env.HQ_FOO' "$T/.claude/settings.local.json")" = "1" ] \
     && [ "$(jq -c '.permissions.allow' "$T/.claude/settings.local.json")" = '["Bash(git:*)"]' ]; then
    ok "$ENGINE: local hooks removed, permissions and env kept"
  else
    fail "$ENGINE: local hooks removed, permissions and env kept" "$(cat "$T/.claude/settings.local.json")"
  fi

  BK_JSON="$(find "$T/workspace/.hq-update-check/settings-backups" -name settings.json 2>/dev/null | head -1)"
  BK_LOCAL="$(find "$T/workspace/.hq-update-check/settings-backups" -name settings.local.json 2>/dev/null | head -1)"
  if [ -n "$BK_JSON" ] && [ -n "$BK_LOCAL" ]; then
    ok "$ENGINE: backups written"
  else
    fail "$ENGINE: backups written" "$(find "$T/workspace" -type f 2>/dev/null | tr '\n' ' ')"
  fi

  # Idempotent on a healed tree.
  OUT2="$(HOME="$PIN_HOME" USERPROFILE="$PIN_HOME" PATH="$PIN_BIN:$PATH" HQ_HOOK_ENGINE=$ENGINE bash "$SCRIPT" "$T")"
  if [ -z "$OUT2" ]; then
    ok "$ENGINE: healed tree is a silent no-op"
  else
    fail "$ENGINE: healed tree is a silent no-op" "$OUT2"
  fi

  # settings.local.json disableArtifact:false is copied into settings.json
  # because Claude does not honor a local override for this key.
  A="$TMP/artifact-opt-out"
  mkdir -p "$A/.claude" "$A/core/scripts"
  cp "$ROOT/core/scripts/hook-lib.sh" "$A/core/scripts/hook-lib.sh"
  cp "$ROOT/.claude/settings.json" "$A/.claude/settings.json"
  printf '%s\n' '{"disableArtifact": false}' > "$A/.claude/settings.local.json"
  OUTA="$(HQ_HOOK_ENGINE=$ENGINE bash "$SCRIPT" "$A")"
  if [[ "$OUTA" == *"applied disableArtifact override"* ]] \
     && [ "$(jq -r '.disableArtifact' "$A/.claude/settings.json")" = "false" ] \
     && [ "$(jq -r '.disableArtifact' "$A/.claude/settings.local.json")" = "false" ]; then
    ok "$ENGINE: local disableArtifact false is copied into settings.json"
  else
    fail "$ENGINE: local disableArtifact false is copied into settings.json" "out=$OUTA base=$(jq -c '.disableArtifact' "$A/.claude/settings.json")"
  fi
  OUTA2="$(HQ_HOOK_ENGINE=$ENGINE bash "$SCRIPT" "$A")"
  if [ -z "$OUTA2" ] && [ "$(jq -r '.disableArtifact' "$A/.claude/settings.json")" = "false" ]; then
    ok "$ENGINE: artifact override is idempotent"
  else
    fail "$ENGINE: artifact override is idempotent" "out=$OUTA2"
  fi
  N="$TMP/artifact-no-local"
  mkdir -p "$N/.claude" "$N/core/scripts"
  cp "$ROOT/core/scripts/hook-lib.sh" "$N/core/scripts/hook-lib.sh"
  cp "$ROOT/.claude/settings.json" "$N/.claude/settings.json"
  HQ_HOOK_ENGINE=$ENGINE bash "$SCRIPT" "$N" >/dev/null
  OUTN="$(HQ_HOOK_ENGINE=$ENGINE bash "$SCRIPT" "$N")"
  if [ -z "$OUTN" ] && [ "$(jq -r '.disableArtifact' "$N/.claude/settings.json")" = "true" ]; then
    ok "$ENGINE: shipped disableArtifact true stays without a local override"
  else
    fail "$ENGINE: shipped disableArtifact true stays without a local override" "out=$OUTN val=$(jq -c '.disableArtifact' "$N/.claude/settings.json")"
  fi

  # Missing settings.json is a silent no-op (caller still runs rescue).
  M="$TMP/missing"; mkdir -p "$M/.claude" "$M/core/scripts"
  cp "$ROOT/core/scripts/hook-lib.sh" "$M/core/scripts/hook-lib.sh"
  OUT3="$(HQ_HOOK_ENGINE=$ENGINE bash "$SCRIPT" "$M")"
  RC=$?
  if [ "$RC" -eq 0 ] && [ -z "$OUT3" ]; then
    ok "$ENGINE: missing settings.json is a silent no-op"
  else
    fail "$ENGINE: missing settings.json is a silent no-op" "rc=$RC out=$OUT3"
  fi

  rm -rf "$TMP"
done

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
