#!/bin/bash
export BASH_ENV=/dev/null
# hq-core: public
# Managed by hq-cli (hq reindex / sync-core) — fail-closed user-global Grok hook bridge.

_hq_is_root() {
  [ -n "$1" ] || return 1
  if [ -f "$1/core/core.yaml" ] && [ -f "$1/companies/manifest.yaml" ]; then
    return 0
  fi
  if [ -f "$1/.grok/hooks/hq-grok-hook-adapter.sh" ] && [ -f "$1/.claude/hooks/hook-gate.sh" ]; then
    return 0
  fi
  return 1
}

_hq_is_lifecycle() {
  case "$1" in
    Stop|StopCancelled|StopFailure|SessionStart|SessionEnd|SubagentStart|SubagentStop|Notification|PostToolUseFailure|PermissionDenied|PostCompact) return 0 ;;
    *) return 1 ;;
  esac
}

HQ_ROOT=""
for candidate in "${GROK_WORKSPACE_ROOT:-}" "${CLAUDE_PROJECT_DIR:-}"; do
  if _hq_is_root "$candidate"; then
    HQ_ROOT="$(cd "$candidate" 2>/dev/null && pwd -P)"
    break
  fi
done

if [ -z "$HQ_ROOT" ]; then
  dir="$(pwd -P 2>/dev/null || pwd)"
  while [ -n "$dir" ] && [ "$dir" != "/" ]; do
    if _hq_is_root "$dir"; then
      HQ_ROOT="$dir"
      break
    fi
    parent="$(dirname "$dir")"
    [ "$parent" != "$dir" ] || break
    dir="$parent"
  done
fi

if [ -z "$HQ_ROOT" ]; then
  cat >/dev/null 2>&1 || true
  exit 0
fi

ADAPTER="$HQ_ROOT/.grok/hooks/hq-grok-hook-adapter.sh"
if [ -f "$ADAPTER" ]; then
  exec /bin/bash "$ADAPTER"
fi

PAYLOAD="$(cat)"
RAW_EVENT=""
if command -v jq >/dev/null 2>&1; then
  if [ -z "$PAYLOAD" ]; then
    RAW_EVENT="${GROK_HOOK_EVENT:-}"
  elif jq -e 'type == "object"' <<< "$PAYLOAD" >/dev/null 2>&1; then
    # Payload hookEventName/hook_event_name first, ignore top-level .event, then
    # GROK_HOOK_EVENT. Intentionally stricter than hq-grok-hook-adapter.sh: any
    # payload carrying toolName/tool_name (unless already an explicit tool event)
    # is forced to PreToolUse so GROK_HOOK_EVENT cannot downgrade a tool call.
    RAW_EVENT="$(jq -r '((.hookEventName // .hook_event_name // "") | tostring) as $ev | if ($ev == "PostToolUse" or $ev == "post_tool_use" or $ev == "PostToolUseFailure" or $ev == "post_tool_use_failure" or $ev == "PermissionDenied" or $ev == "permission_denied" or $ev == "PreToolUse" or $ev == "pre_tool_use") then $ev elif (.toolName // .tool_name // null) != null then "PreToolUse" else $ev end' <<< "$PAYLOAD" 2>/dev/null || true)"
    if [ -z "$RAW_EVENT" ]; then
      RAW_EVENT="${GROK_HOOK_EVENT:-}"
    fi
  fi
else
  case "$PAYLOAD" in
    *'"tool_name"'*|*'"toolName"'*) RAW_EVENT="PreToolUse" ;;
    "") RAW_EVENT="${GROK_HOOK_EVENT:-}" ;;
    *) RAW_EVENT="" ;;
  esac
fi

case "$RAW_EVENT" in
  PreToolUse|pre_tool_use) EVENT="PreToolUse" ;;
  PostToolUse|post_tool_use) EVENT="PostToolUse" ;;
  PostToolUseFailure|post_tool_use_failure) EVENT="PostToolUseFailure" ;;
  PermissionDenied|permission_denied) EVENT="PermissionDenied" ;;
  UserPromptSubmit|user_prompt_submit) EVENT="UserPromptSubmit" ;;
  PreCompact|pre_compact) EVENT="PreCompact" ;;
  PostCompact|post_compact) EVENT="PostCompact" ;;
  Stop|stop) EVENT="Stop" ;;
  StopCancelled|stop_cancelled) EVENT="StopCancelled" ;;
  StopFailure|stop_failure) EVENT="StopFailure" ;;
  SessionStart|session_start) EVENT="SessionStart" ;;
  SessionEnd|session_end) EVENT="SessionEnd" ;;
  SubagentStart|subagent_start) EVENT="SubagentStart" ;;
  SubagentStop|subagent_stop) EVENT="SubagentStop" ;;
  Notification|notification) EVENT="Notification" ;;
  *) EVENT="" ;;
esac

if [ -n "$EVENT" ] && [ -z "${HQ_GROK_BRIDGE_STUB:-}" ]; then
  BIN_DIR="${HOME:-}/.hq/bin/hq-hook/stable"
  ENGINE=""
  for c in "$BIN_DIR/hq-hook.app/Contents/MacOS/hq-hook" "$BIN_DIR/hq-hook" "$BIN_DIR/hq-hook.exe"; do
    if [ -f "$c" ] && [ -x "$c" ]; then ENGINE="$c"; break; fi
  done
  if [ -n "$ENGINE" ]; then
    export HQ_GROK_BRIDGE_STUB=1
    TIMEOUT_SEC="${HQ_GROK_BRIDGE_TIMEOUT_SEC:-15}"
    # Probe for GNU timeout (`timeout --version`) so Windows Git Bash does not
    # accidentally invoke System32/timeout.exe with incompatible flags.
    if command -v timeout >/dev/null 2>&1 && timeout --version >/dev/null 2>&1; then
      timeout "${TIMEOUT_SEC}s" "$ENGINE" run --host grok "$EVENT" --hq-root "$HQ_ROOT" --in-hq-tree <<< "$PAYLOAD"
      RC=$?
    elif command -v perl >/dev/null 2>&1; then
      LC_ALL=C perl -e 'my $t = shift; alarm $t; exec @ARGV or exit 127' "$TIMEOUT_SEC" "$ENGINE" run --host grok "$EVENT" --hq-root "$HQ_ROOT" --in-hq-tree <<< "$PAYLOAD"
      RC=$?
    else
      "$ENGINE" run --host grok "$EVENT" --hq-root "$HQ_ROOT" --in-hq-tree <<< "$PAYLOAD"
      RC=$?
    fi
    if [ "$RC" -eq 0 ]; then
      exit 0
    fi
    if _hq_is_lifecycle "$EVENT"; then
      # Preserve exit 2 from hq-hook (e.g. Stop checkpoint gate; note that CLI
      # usage errors also exit 2 and pass through); map other non-0 exits
      # (crashes, timeouts, exit 1) to 0 on lifecycle events.
      if [ "$RC" -eq 2 ]; then
        exit 2
      fi
      exit 0
    fi
    exit 2
  fi
fi

echo "HQ grok hook adapter and hq-hook not found for ${EVENT:-unknown} in $HQ_ROOT; failing closed on guard events." >&2
if _hq_is_lifecycle "$EVENT"; then
  exit 0
fi
exit 2
