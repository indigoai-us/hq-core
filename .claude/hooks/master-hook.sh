#!/bin/bash
# master-hook.sh — compatibility stub for sessions that still hold the old hook settings.
#
# HQ's hooks now run through the hq-hook engine, and .claude/settings.json calls it
# directly. Sessions started before an update keep the settings they loaded, which
# run `bash "$CLAUDE_PROJECT_DIR/.claude/hooks/master-hook.sh" <Event>`. If this file
# is missing, that command exits 127 with no output and the host lets the tool call
# through unchecked. This stub keeps those sessions on the engine:
#
#   - it finds hq-hook the same way the shipped settings do and runs
#     `hq-hook run --host claude <Event> --hq-root <this HQ root>`, passing stdin
#     through, so the answer is the engine's own;
#   - a caller that sets HQ_HARNESS=codex (the hosted bot adapter does) is sent to
#     `hq-hook run --host codex`, whose refusal is a non-zero exit, which is what
#     those adapters read. Any other harness fails closed: a Claude-shaped answer
#     would turn an ask into an allow;
#   - engine failures block PreToolUse. Recognized non-guard events warn
#     and proceed. An explicit native denial keeps its exit status;
#   - HQ_MASTER_HOOK_STUB prevents a settings entry from re-entering this stub.
#
# Remove this stub once no supported release ships settings that call it.

EVENT="${1:-}"
HQ_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd -P)"

failure_status=2
case "$EVENT" in
  PreToolUse) ;;
  PostToolUse|PostToolUseFailure|PermissionDenied|UserPromptSubmit|PreCompact|PostCompact|Stop|SubagentStop|SubagentStart|SessionStart|SessionEnd|Notification) failure_status=0 ;;
  *)
    failure_status=0
    payload=""
    while IFS= read -r -d '' part; do
      payload="$payload$part"
    done
    payload="$payload$part"
    case "$payload" in
      *'"tool_name"'*|*'"toolName"'*|*'"PreToolUse"'*|*'"pre_tool_use"'*) failure_status=2 ;;
    esac
    # On an unlabeled invocation, Node can recognize a valid guard
    # envelope. This path never runs the engine or treats Node output as a verdict.
    if command -v node >/dev/null 2>&1 && printf '%s' "$payload" | NODE_OPTIONS= NODE_PATH= node -e '
      try {
        const body = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
        const keys = ["tool_name", "toolName", "tool_input", "toolInput"];
        const events = [body?.hook_event_name, body?.hookEventName];
        if (body && typeof body === "object" && (keys.some((key) => Object.hasOwn(body, key)) ||
          events.some((event) => event === "PreToolUse" || event === "pre_tool_use"))) process.exit(0);
      } catch {}
      process.exit(1);
    ' >/dev/null 2>&1; then
      failure_status=2
    fi
    ;;
esac

fail() {
  printf 'HQ Claude hook: %s; run hq rescue -y && hq reindex.\n' "$1" >&2
  exit "$failure_status"
}

case "$EVENT" in
  PreToolUse|PostToolUse|PostToolUseFailure|PermissionDenied|UserPromptSubmit|PreCompact|PostCompact|Stop|SubagentStop|SubagentStart|SessionStart|SessionEnd|Notification) ;;
  "") fail "master-hook.sh was called without an event name" ;;
  *) fail "master-hook.sh was called with an unrecognized event name" ;;
esac
case "${HQ_HARNESS:-claude}" in
  claude) engine_host=claude ;;
  codex) engine_host=codex ;;
  *) fail "master-hook.sh serves Claude Code and Codex callers only, but HQ_HARNESS is ${HQ_HARNESS}; cannot handle $EVENT" ;;
esac
# Re-entry guard: some engine paths still run a settings entry that names this file.
# If hq-hook comes back here, stop instead of looping.
[ -z "${HQ_MASTER_HOOK_STUB:-}" ] || fail "master-hook stub re-entered from hq-hook for $EVENT; avoiding a hook loop"
export HQ_MASTER_HOOK_STUB=1
[ -n "$HQ_ROOT" ] || fail "master-hook.sh could not resolve the HQ root"

BIN_DIR="${HOME:-}/.hq/bin/hq-hook/stable"
h=""
for c in "$BIN_DIR/hq-hook.app/Contents/MacOS/hq-hook" "$BIN_DIR/hq-hook" "$BIN_DIR/hq-hook.exe"; do
  if [ -f "$c" ] && [ -x "$c" ]; then h="$c"; break; fi
done
[ -n "$h" ] || fail "hq-hook not found in the stable installation for $EVENT"

# PreToolUse runs under the same 20 s watchdog as the registered launchers, so a
# hung engine refuses before the host timeout. Expiry (124/137/142) and a missing
# provider (125) are not 0 or 2, so they fail closed below. Lifecycle events run
# unbounded and fail open on any engine fault.
run_hq_pretool() { if command -v timeout >/dev/null 2>&1 && timeout --version >/dev/null 2>&1; then timeout --kill-after=1s 20s "$@"; elif [ "${OS:-}" = Windows_NT ] && [ -x /usr/bin/timeout ] && /usr/bin/timeout --version >/dev/null 2>&1; then /usr/bin/timeout --kill-after=1s 20s "$@"; elif [ "${OS:-}" != Windows_NT ] && command -v perl >/dev/null 2>&1; then HQ_PERL_LC_ALL="${LC_ALL-}" HQ_PERL_LC_ALL_SET="${LC_ALL+1}" LC_ALL=C perl -e "if (\$ENV{HQ_PERL_LC_ALL_SET}) { \$ENV{LC_ALL} = \$ENV{HQ_PERL_LC_ALL}; } else { delete \$ENV{LC_ALL}; } delete @ENV{qw(HQ_PERL_LC_ALL HQ_PERL_LC_ALL_SET)}; alarm 20; exec @ARGV or exit 127" "$@"; else return 125; fi; }
if [ "$EVENT" = PreToolUse ]; then
  run_hq_pretool "$h" run --host "$engine_host" "$EVENT" --hq-root "$HQ_ROOT"
else
  "$h" run --host "$engine_host" "$EVENT" --hq-root "$HQ_ROOT"
fi
status=$?
[ "$status" -ne 0 ] || exit 0
[ "$status" -ne 2 ] || exit 2
fail "native hook engine failed for $EVENT (exit $status)"
