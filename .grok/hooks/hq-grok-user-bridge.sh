#!/bin/bash
export BASH_ENV=/dev/null
# hq-core: public
# Managed by hq-cli (hq reindex / sync-core) — fail-closed user-global Grok hook bridge.

_hq_is_root() {
  [ -n "$1" ] || return 1
  if [ -f "$1/core/core.yaml" ] && [ -f "$1/companies/manifest.yaml" ]; then
    return 0
  fi
  if [ -f "$1/.grok/hooks/hq-grok-hook-adapter.sh" ] && [ -f "$1/.claude/hooks/hook-registry.json" ]; then
    return 0
  fi
  return 1
}

_hq_is_lifecycle() {
  case "$1" in
    Stop|StopCancelled|StopFailure|SessionStart|SessionEnd|SubagentStart|SubagentStop|Notification|PostToolUse|PostToolUseFailure|PermissionDenied|UserPromptSubmit|PreCompact|PostCompact) return 0 ;;
    *) return 1 ;;
  esac
}

_hq_grok_declared_event() {
  case "${GROK_HOOK_EVENT:-}" in
    Stop|stop) echo Stop ;;
    StopCancelled|stop_cancelled) echo StopCancelled ;;
    StopFailure|stop_failure) echo StopFailure ;;
    SessionStart|session_start) echo SessionStart ;;
    SessionEnd|session_end) echo SessionEnd ;;
    SubagentStart|subagent_start) echo SubagentStart ;;
    SubagentStop|subagent_stop) echo SubagentStop ;;
    Notification|notification) echo Notification ;;
    PostToolUse|post_tool_use) echo PostToolUse ;;
    PostToolUseFailure|post_tool_use_failure) echo PostToolUseFailure ;;
    PermissionDenied|permission_denied) echo PermissionDenied ;;
    UserPromptSubmit|user_prompt_submit) echo UserPromptSubmit ;;
    PreCompact|pre_compact) echo PreCompact ;;
    PostCompact|post_compact) echo PostCompact ;;
    *) echo "" ;;
  esac
}

# Called when no parser could read the hook event from the payload (jq failed,
# or jq is absent and Node is absent or failed). Refuse when the raw text could
# name a tool call: "tool" (which covers PreToolUse and pre_tool_use, quoted or
# not), a string starting with "pre, or a \u escape that could hide a key. A
# lifecycle event the host declared in GROK_HOOK_EVENT keeps failing open.
# Builtins only: PATH may hold no external tools here.
_hq_refuse_tool_like_text() {
  _hq_is_lifecycle "$(_hq_grok_declared_event)" && return 0
  shopt -s nocasematch
  case "$payload" in
    *tool*|*'"pre'*|*'\u'*) failure_status=2 ;;
  esac
  shopt -u nocasematch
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

# Match the cached forwarder's fault classification, without depending on
# the checkout's adapter being present.
failure_status=0
payload=""
corrupt=0
while IFS= read -r -d '' part; do
  payload="$payload$part"
  corrupt=1
done
payload="$payload$part"
case "$payload" in
  *'"tool_name"'*|*'"toolName"'*|*'"PreToolUse"'*|*'"pre_tool_use"'*) failure_status=2 ;;
esac
case "${GROK_HOOK_EVENT:-}" in PreToolUse|pre_tool_use) failure_status=2 ;; esac
RAW_EVENT=""
if [ -n "$payload" ] && command -v jq >/dev/null 2>&1; then
  selector='if has("hookEventName") and has("hook_event_name") and .hookEventName != .hook_event_name
then null else (.hookEventName // .hook_event_name) end'
  classify='if has("toolName") or has("tool_name") or has("toolInput") or has("tool_input") then
  if (["PreToolUse","pre_tool_use","PostToolUse","post_tool_use",
       "PostToolUseFailure","post_tool_use_failure","PermissionDenied","permission_denied"] | index($declared)) != null
  then $declared else "PreToolUse" end
else $declared | strings | select(test("\\A[A-Za-z_]+\\z")) end'
  RAW_EVENT="$(printf '%s' "$payload" | jq -ers \
    "if length == 1 and (.[0] | type == \"object\") then .[0] | ($selector) as \$declared | ($classify) else empty end" \
    2>/dev/null)" || { RAW_EVENT=""; _hq_refuse_tool_like_text; }
  RAW_EVENT="${RAW_EVENT%$'\r'}"
elif [ -n "$payload" ]; then
  # When jq is unavailable, an installed Node can still recognize a valid guard
  # envelope. This path never runs the engine or treats Node output as a verdict.
  # Node exits 0 for a guard envelope, 1 for a parsed non-guard payload and
  # 3 when the payload cannot be parsed.
  node_status=3
  if command -v node >/dev/null 2>&1; then
    printf '%s' "$payload" | NODE_OPTIONS= NODE_PATH= node -e '
    let body;
    try {
      body = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
    } catch { process.exit(3); }
    const keys = ["tool_name", "toolName", "tool_input", "toolInput"];
    const events = [body?.hook_event_name, body?.hookEventName];
    if (body && typeof body === "object" && (keys.some((key) => Object.hasOwn(body, key)) ||
      events.some((event) => event === "PreToolUse" || event === "pre_tool_use"))) process.exit(0);
    process.exit(1);
  ' >/dev/null 2>&1
    node_status=$?
  fi
  case "$node_status" in
    0) failure_status=2 ;;
    1) ;;
    *) _hq_refuse_tool_like_text ;;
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

if [ "$EVENT" = PreToolUse ]; then failure_status=2; fi
case "${GROK_HOOK_EVENT:-}:$EVENT" in
  PreToolUse:PreToolUse|pre_tool_use:PreToolUse) ;;
  PreToolUse:*|pre_tool_use:*) EVENT=""; failure_status=2 ;;
esac
if [ "$corrupt" -eq 0 ] && _hq_is_lifecycle "$EVENT"; then failure_status=0; fi

if [ "$corrupt" -eq 0 ] && [ -n "$EVENT" ] && [ -z "${HQ_GROK_BRIDGE_STUB:-}" ]; then
  BIN_DIR="${HOME:-}/.hq/bin/hq-hook/stable"
  ENGINE=""
  for c in "$BIN_DIR/hq-hook.app/Contents/MacOS/hq-hook" "$BIN_DIR/hq-hook" "$BIN_DIR/hq-hook.exe"; do
    if [ -f "$c" ] && [ -x "$c" ]; then ENGINE="$c"; break; fi
  done
  if [ -n "$ENGINE" ]; then
    export HQ_GROK_BRIDGE_STUB=1
    TIMEOUT_SEC="${HQ_GROK_BRIDGE_TIMEOUT_SEC:-15}"
    # PreToolUse runs under the same 20 s watchdog as every other launcher.
    # Expiry (124/137/142) and a missing provider (125) are not 0 or 2, so they
    # refuse below. Lifecycle events keep the bridge's own bounded run and fail
    # open.
    run_hq_pretool() { if command -v timeout >/dev/null 2>&1 && timeout --version >/dev/null 2>&1; then timeout --kill-after=1s 20s "$@"; elif [ "${OS:-}" = Windows_NT ] && [ -x /usr/bin/timeout ] && /usr/bin/timeout --version >/dev/null 2>&1; then /usr/bin/timeout --kill-after=1s 20s "$@"; elif [ "${OS:-}" != Windows_NT ] && command -v perl >/dev/null 2>&1; then HQ_PERL_LC_ALL="${LC_ALL-}" HQ_PERL_LC_ALL_SET="${LC_ALL+1}" LC_ALL=C perl -e "if (\$ENV{HQ_PERL_LC_ALL_SET}) { \$ENV{LC_ALL} = \$ENV{HQ_PERL_LC_ALL}; } else { delete \$ENV{LC_ALL}; } delete @ENV{qw(HQ_PERL_LC_ALL HQ_PERL_LC_ALL_SET)}; alarm 20; exec @ARGV or exit 127" "$@"; else return 125; fi; }
    if [ "$EVENT" = PreToolUse ]; then
      run_hq_pretool "$ENGINE" run --host grok "$EVENT" --hq-root "$HQ_ROOT" --in-hq-tree < <(printf '%s' "$payload")
      RC=$?
    # Probe for GNU timeout (`timeout --version`) so Windows Git Bash does not
    # accidentally invoke System32/timeout.exe with incompatible flags.
    elif command -v timeout >/dev/null 2>&1 && timeout --version >/dev/null 2>&1; then
      timeout "${TIMEOUT_SEC}s" "$ENGINE" run --host grok "$EVENT" --hq-root "$HQ_ROOT" --in-hq-tree < <(printf '%s' "$payload")
      RC=$?
    elif [ "${OS:-}" != Windows_NT ] && command -v perl >/dev/null 2>&1; then
      LC_ALL=C perl -e 'my $t = shift; alarm $t; exec @ARGV or exit 127' "$TIMEOUT_SEC" "$ENGINE" run --host grok "$EVENT" --hq-root "$HQ_ROOT" --in-hq-tree < <(printf '%s' "$payload")
      RC=$?
    else
      "$ENGINE" run --host grok "$EVENT" --hq-root "$HQ_ROOT" --in-hq-tree < <(printf '%s' "$payload")
      RC=$?
    fi
    if [ "$RC" -eq 0 ]; then
      exit 0
    fi
    if [ "$RC" -ne 2 ]; then
      printf 'HQ Grok native hook failed; run hq rescue -y && hq reindex.\n' >&2
    fi
    if _hq_is_lifecycle "$EVENT"; then
      # Preserve native verdict 2, including a Stop checkpoint gate.
      # Native usage faults, crashes and timeouts allow lifecycle events.
      if [ "$RC" -eq 2 ]; then
        exit 2
      fi
      exit 0
    fi
    exit 2
  fi
fi

printf 'HQ Grok hook could not run; run hq rescue -y && hq reindex.\n' >&2
exit "$failure_status"
