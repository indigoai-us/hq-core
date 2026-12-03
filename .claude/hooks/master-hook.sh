#!/bin/bash
# master-hook.sh — compatibility stub for sessions that still hold the old hook settings.
#
# HQ's hooks now run through the hq-hook engine, and .claude/settings.json calls it
# directly. Sessions started before an update keep the settings they loaded, which
# run `bash "$CLAUDE_PROJECT_DIR/.claude/hooks/master-hook.sh" <Event>`. If this file
# is missing, that command exits 127 with no output and the host lets the tool call
# through unchecked. This stub keeps those sessions on the engine:
#
#   - it finds hq-hook the same way the shipped settings do and execs
#     `hq-hook run --host claude <Event> --hq-root <this HQ root>`, passing stdin
#     through, so the answer is the engine's own;
#   - it serves Claude Code only. When another harness calls it (HQ_HARNESS set to
#     anything but claude), it fails closed instead: those adapters read only a
#     non-zero exit as a refusal, so a Claude-shaped answer would turn an ask into
#     an allow;
#   - when it cannot run the engine (no hq-hook, no event name, re-entry), it fails
#     closed with exit 2 and a reason, except on Stop, SubagentStop, SubagentStart,
#     SessionStart, SessionEnd and Notification, where it prints the reason and
#     exits 0 so a turn cannot get stuck;
#   - it sets HQ_MASTER_HOOK_STUB=1 before exec, and treats finding it already set
#     as re-entry (hq-hook running a settings entry that names this file).
#
# Remove this stub once no supported release ships settings that call it.

EVENT="${1:-}"
HQ_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd -P)"

fail() {
  echo "HQ hooks: $1" >&2
  case "$EVENT" in
    Stop|SubagentStop|SubagentStart|SessionStart|SessionEnd|Notification) exit 0 ;;
    *) exit 2 ;;
  esac
}

[ -n "$EVENT" ] || fail "master-hook.sh was called without an event name; failing closed."
case "${HQ_HARNESS:-claude}" in
  claude) ;;
  *) fail "master-hook.sh serves Claude Code only, but HQ_HARNESS is ${HQ_HARNESS}; failing closed for $EVENT." ;;
esac
# Re-entry guard: some engine paths still run a settings entry that names this file.
# If hq-hook comes back here, stop instead of looping.
[ -z "${HQ_MASTER_HOOK_STUB:-}" ] || fail "master-hook stub re-entered from hq-hook for $EVENT; failing closed instead of looping."
export HQ_MASTER_HOOK_STUB=1
[ -n "$HQ_ROOT" ] || fail "master-hook.sh could not resolve the HQ root; failing closed."

BIN_DIR="${HOME:-}/.hq/bin/hq-hook/stable"
h=""
for c in "$BIN_DIR/hq-hook.app/Contents/MacOS/hq-hook" "$BIN_DIR/hq-hook" "$BIN_DIR/hq-hook.exe"; do
  if [ -f "$c" ] && [ -x "$c" ]; then h="$c"; break; fi
done
[ -n "$h" ] || fail "hq-hook not found under $BIN_DIR, so this $EVENT check cannot run; failing closed. Run: hq reindex --repo-root \"$HQ_ROOT\", then restart this session."

# shellcheck disable=SC2093  # the line after exec runs only when exec fails
exec "$h" run --host claude "$EVENT" --hq-root "$HQ_ROOT"
# exec only returns when it could not start hq-hook.
fail "hq-hook at $h could not be started; failing closed."
