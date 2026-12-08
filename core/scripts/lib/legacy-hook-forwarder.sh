#!/bin/bash
# Transport for cached Codex/Grok configurations which send the event on stdin.
# Policy decisions and output formatting belong to hq-hook.
host="$1"
root="$2"
failure_status=0
fail() {
  printf 'HQ %s hook: %s; run hq rescue -y && hq reindex.\n' "$host" "$1" >&2
  exit "$failure_status"
}

# Called when no parser could read the hook event from the payload (jq failed,
# or jq is absent and Node is absent or failed). Refuse when the raw text could
# name a tool call: "tool" (which covers PreToolUse and pre_tool_use, quoted or
# not), a string starting with "pre, or a \u escape that could hide a key. A
# lifecycle event Grok declared in GROK_HOOK_EVENT keeps failing open.
# Builtins only: PATH may hold no external tools here.
refuse_tool_like_text() {
  if [ "$host" = grok ]; then
    case "${GROK_HOOK_EVENT:-}" in
      Stop|stop|StopCancelled|stop_cancelled|StopFailure|stop_failure|\
      SessionStart|session_start|SessionEnd|session_end|\
      SubagentStart|subagent_start|SubagentStop|subagent_stop|\
      Notification|notification|PostToolUse|post_tool_use|\
      PostToolUseFailure|post_tool_use_failure|PermissionDenied|permission_denied|\
      UserPromptSubmit|user_prompt_submit|PreCompact|pre_compact|\
      PostCompact|post_compact) return 0 ;;
    esac
  fi
  shopt -s nocasematch
  case "$payload" in
    *tool*|*'"pre'*|*'\u'*) failure_status=2 ;;
  esac
  shopt -u nocasematch
}

# Inspect the complete envelope for credential-class markers, including
# bytes after a NUL. Corrupt input is classified but never sent to the engine.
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
if [ "$host" = grok ]; then
  case "${GROK_HOOK_EVENT:-}" in PreToolUse|pre_tool_use) failure_status=2 ;; esac
fi
if [ -z "$payload" ]; then
  if [ "$host" = grok ] && [ -n "${GROK_HOOK_EVENT:-}" ]; then
    fail "hook payload is empty for its Grok event"
  fi
  fail "hook payload is empty"
fi
case "$host" in
  codex) selector='.hook_event_name' ;;
  grok) selector='if has("hookEventName") and has("hook_event_name") and .hookEventName != .hook_event_name
then null else (.hookEventName // .hook_event_name) end' ;;
  *) fail "unknown host" ;;
esac
if ! command -v jq >/dev/null 2>&1; then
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
    *) refuse_tool_like_text ;;
  esac
  fail "jq is unavailable to read the hook event"
fi
# Only an explicit event from a parsed host payload can establish lifecycle.
# Ambient event names cannot replace a missing or conflicting label.
classify='if has("toolName") or has("tool_name") or has("toolInput") or has("tool_input") then
  if (["PreToolUse","pre_tool_use","PostToolUse","post_tool_use",
       "PostToolUseFailure","post_tool_use_failure","PermissionDenied","permission_denied"] | index($declared)) != null
  then $declared else "PreToolUse" end
else $declared | strings | select(test("\\A[A-Za-z_]+\\z")) end'
raw="$(printf '%s' "$payload" | jq -ers \
  "if length == 1 and (.[0] | type == \"object\") then .[0] | ($selector) as \$declared | ($classify) else empty end" \
  2>/dev/null)" || { refuse_tool_like_text; fail "cannot read the hook event from the payload"; }
raw="${raw%$'\r'}"
case "$raw" in
  PreToolUse|pre_tool_use) event=PreToolUse ;;
  PostToolUse|post_tool_use) event=PostToolUse ;;
  PostToolUseFailure|post_tool_use_failure) event=PostToolUseFailure ;;
  PermissionDenied|permission_denied) event=PermissionDenied ;;
  UserPromptSubmit|user_prompt_submit) event=UserPromptSubmit ;;
  PreCompact|pre_compact) event=PreCompact ;;
  PostCompact|post_compact) event=PostCompact ;;
  Stop|stop) event=Stop ;;
  StopCancelled|stop_cancelled) event=StopCancelled ;;
  StopFailure|stop_failure) event=StopFailure ;;
  SessionStart|session_start) event=SessionStart ;;
  SessionEnd|session_end) event=SessionEnd ;;
  SubagentStart|subagent_start) event=SubagentStart ;;
  SubagentStop|subagent_stop) event=SubagentStop ;;
  Notification|notification) event=Notification ;;
  *) fail "unknown hook event" ;;
esac
if [ "$event" = PreToolUse ]; then failure_status=2; fi
if [ "$host" = grok ]; then
  case "${GROK_HOOK_EVENT:-}:$event" in
    PreToolUse:PreToolUse|pre_tool_use:PreToolUse) ;;
    PreToolUse:*|pre_tool_use:*) fail "the Grok guard event disagrees with its payload" ;;
  esac
fi
[ "$corrupt" -eq 0 ] || fail "hook payload contains a NUL byte"
if [ "$event" != PreToolUse ]; then failure_status=0; fi

[ -z "${HQ_LEGACY_HOOK_FORWARDER:-}" ] || fail "native launcher re-entered"
export HQ_LEGACY_HOOK_FORWARDER=1
[ -n "${HOME:-}" ] || fail "cannot locate the stable hook installation"
stable="$HOME/.hq/bin/hq-hook/stable"
# PreToolUse runs under the same 20 s watchdog as the registered launchers, so
# a hung engine refuses before the host timeout. Expiry (124/137/142) and a
# missing provider (125) are not 0 or 2, so they fail closed below. Lifecycle
# events run unbounded and fail open on any engine fault.
run_hq_pretool() { if command -v timeout >/dev/null 2>&1 && timeout --version >/dev/null 2>&1; then timeout --kill-after=1s 20s "$@"; elif [ "${OS:-}" = Windows_NT ] && [ -x /usr/bin/timeout ] && /usr/bin/timeout --version >/dev/null 2>&1; then /usr/bin/timeout --kill-after=1s 20s "$@"; elif [ "${OS:-}" != Windows_NT ] && command -v perl >/dev/null 2>&1; then HQ_PERL_LC_ALL="${LC_ALL-}" HQ_PERL_LC_ALL_SET="${LC_ALL+1}" LC_ALL=C perl -e "if (\$ENV{HQ_PERL_LC_ALL_SET}) { \$ENV{LC_ALL} = \$ENV{HQ_PERL_LC_ALL}; } else { delete \$ENV{LC_ALL}; } delete @ENV{qw(HQ_PERL_LC_ALL HQ_PERL_LC_ALL_SET)}; alarm 20; exec @ARGV or exit 127" "$@"; else return 125; fi; }
for engine in "$stable/hq-hook.app/Contents/MacOS/hq-hook" "$stable/hq-hook" "$stable/hq-hook.exe"; do
  if [ -f "$engine" ] && [ -x "$engine" ]; then
    if [ "$event" = PreToolUse ]; then
      printf '%s' "$payload" | run_hq_pretool "$engine" run --host "$host" "$event" --hq-root "$root"
    else
      printf '%s' "$payload" | "$engine" run --host "$host" "$event" --hq-root "$root"
    fi
    status=$?
    case "$status" in
      0) exit 0 ;;
      2) exit 2 ;;
      *) fail "native hook engine failed for $event (exit $status)" ;;
    esac
  fi
done
fail "stable hq-hook is missing"
