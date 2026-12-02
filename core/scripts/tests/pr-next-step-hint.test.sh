#!/usr/bin/env bash
# pr-next-step-hint.test.sh
#
# After a PR opens (raw `gh pr create` or core/scripts/hq-pr-create.sh), the
# PostToolUse hook pr-fingerprint-footer.sh tells the model to recommend HQ's
# own /land or /ship as the next step, and not the host app's Auto-fix or
# auto-merge watch. A dry run, a --web create, a failed create, and unrelated
# commands add nothing.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
HOOK="$ROOT/.claude/hooks/pr-fingerprint-footer.sh"
[ -f "$HOOK" ] || { echo "hook not found: $HOOK"; exit 2; }
PASS=0
FAIL=0
ok() { echo "  ok $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL $1"; FAIL=$((FAIL + 1)); }

command -v jq >/dev/null || { echo "jq required"; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# No core/scripts/hq-pr-create.sh under this project dir, so the fingerprint
# half of the hook stops before any gh call.
mkdir -p "$tmp/proj"

URL="https://github.com/acme/widgets/pull/42"
# Built at runtime so this file's own text never looks like a PR command.
GHPR="gh pr"

run_hook() {
  jq -cn --arg c "$1" --arg o "$2" \
    '{hook_event_name:"PostToolUse",session_id:"t-1",tool_name:"Bash",tool_input:{command:$c},tool_response:{stdout:$o,stderr:"",interrupted:false}}' \
    | CLAUDE_PROJECT_DIR="$tmp/proj" bash "$HOOK" 2>/dev/null
}

context_of() {
  printf '%s' "$1" | jq -r 'select(.hookSpecificOutput.hookEventName == "PostToolUse") | .hookSpecificOutput.additionalContext // empty' 2>/dev/null
}

expect_hint() {
  got="$(run_hook "$2" "$3")"
  ctx="$(context_of "$got")"
  if [ -z "$ctx" ]; then bad "$1 (no next-step context)"; return; fi
  for want in "/land" "/ship" "Auto-fix" "$URL"; do
    case "$ctx" in
      *"$want"*) ;;
      *) bad "$1 (hint lacks $want)"; return ;;
    esac
  done
  ok "$1"
}

expect_silent() {
  got="$(run_hook "$2" "$3")"
  if [ -z "$got" ]; then ok "$1"; else bad "$1 (printed $got)"; fi
}

echo "pr-next-step-hint"
expect_hint "raw create" "$GHPR create -R acme/widgets --draft --title x --body-file /tmp/b.md" "$URL"
expect_hint "create after cd" "cd /abs/repo && $GHPR create --draft --title 'a b' --body x" "Creating pull request...
$URL"
expect_hint "hq-pr-create.sh wrapper" "bash core/scripts/hq-pr-create.sh -R acme/widgets --draft --title x --body y" "$URL"
expect_silent "dry run" "$GHPR create --draft --dry-run --title x" "$URL"
expect_silent "web create" "$GHPR create --draft --web" ""
expect_silent "no PR URL printed" "$GHPR create --draft --title x" "pull request create failed: GraphQL error"
expect_silent "pr view" "$GHPR view 42 -R acme/widgets" "$URL"
expect_silent "create text inside an echo" "echo '$GHPR create --draft'" "$URL"

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
