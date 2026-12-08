#!/bin/bash
# master-hook-compat-stub.test.sh — a session that still holds the old hook settings
# (which run .claude/hooks/master-hook.sh) must get a real answer after an update,
# never a no-answer (exit 127 with empty output lets the host run the tool unchecked).
#
# Builds a scratch HQ root with the shipped stub and a scratch HOME. hq-hook is a
# stand-in script that records its arguments and stdin and answers like the engine.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
STUB="$ROOT/.claude/hooks/master-hook.sh"
pass=0; fail=0
ok()  { printf 'ok   - %s\n' "$1"; pass=$((pass+1)); }
bad() { printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /' | head -15; fail=$((fail+1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/master-hook-stub.XXXXXX")"; trap 'rm -rf "$TMP"' EXIT
HQ="$TMP/hq"; mkdir -p "$HQ/.claude/hooks"
cp "$STUB" "$HQ/.claude/hooks/master-hook.sh"
HQ_REAL="$(cd "$HQ" && pwd -P)"
H="$TMP/home"; BIN="$H/.hq/bin/hq-hook/stable"

install_engine() { # install_engine <layout: app|flat> <answer: block|allow>
  rm -rf "$H/.hq"; local dest
  if [ "$1" = app ]; then dest="$BIN/hq-hook.app/Contents/MacOS/hq-hook"; else dest="$BIN/hq-hook"; fi
  mkdir -p "$(dirname "$dest")"
  cat > "$dest" <<SH
#!/bin/bash
printf '%s\n' "\$*" > "$TMP/args"
cat > "$TMP/stdin"
if [ "$2" = block ]; then echo '{"decision":"block","reason":"engine says no"}'; echo 'BLOCKED: engine says no' >&2; exit 2; fi
echo '{}'; exit 0
SH
  chmod +x "$dest"
}

# The exact command the old settings ran, as the host runs it (sh -c, project dir set).
OLD_CMD='bash "$CLAUDE_PROJECT_DIR/.claude/hooks/master-hook.sh"'
run_old() { # run_old <event> -> RC, OUT, ERR
  rm -f "$TMP/args" "$TMP/stdin"
  OUT="$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"ls"}}' \
    | HOME="$H" CLAUDE_PROJECT_DIR="$HQ" sh -c "$OLD_CMD $1" 2>"$TMP/err")"; RC=$?
  ERR="$(cat "$TMP/err")"
}

# 1. Old settings + engine that blocks: the block reaches the host.
install_engine app block
run_old PreToolUse
if [ "$RC" -eq 2 ] && printf '%s' "$OUT" | grep '"decision":"block"' >/dev/null && printf '%s' "$ERR" | grep 'engine says no' >/dev/null; then ok "old settings: the engine's block reaches the host"; else bad "old settings: engine block passes through (rc=$RC)" "out=$OUT err=$ERR"; fi
[ "$(cat "$TMP/args" 2>/dev/null)" = "run --host claude PreToolUse --hq-root $HQ_REAL" ] && ok "the stub calls hq-hook run with the event and the HQ root" || bad "hq-hook arguments" "$(cat "$TMP/args" 2>/dev/null)"
grep -q '"command":"ls"' "$TMP/stdin" 2>/dev/null && ok "the hook payload reaches hq-hook on stdin" || bad "payload forwarded on stdin" "$(cat "$TMP/stdin" 2>/dev/null)"

# 2. Engine that allows: the allow passes through unchanged.
install_engine app allow
run_old PreToolUse
[ "$RC" -eq 0 ] && [ "$OUT" = '{}' ] && ok "old settings: the engine's allow passes through" || bad "engine allow passes through (rc=$RC)" "$OUT"

# 3. The flat hq-hook layout (non-macOS installs) is found too.
install_engine flat block
run_old UserPromptSubmit
[ "$RC" -eq 2 ] && grep -q 'UserPromptSubmit' "$TMP/args" && ok "the flat hq-hook layout is used when the app bundle is absent" || bad "flat layout (rc=$RC)" "$ERR"

# 4. hq-hook missing: blocking events fail closed with a reason, never 127 or silence.
rm -rf "$H/.hq"
for ev in PreToolUse; do
  run_old "$ev"
  if [ "$RC" -eq 2 ] && printf '%s' "$ERR" | grep 'hq-hook not found' >/dev/null; then ok "no hq-hook: $ev fails closed with a reason"; else bad "no hq-hook: $ev fails closed (rc=$RC)" "$ERR"; fi
done
run_old SomeFutureEvent
if [ "$RC" -eq 2 ] && printf '%s' "$ERR" | grep 'unrecognized event name' >/dev/null; then ok "unlabeled tool input is refused"; else bad "unlabeled tool input is refused (rc=$RC)" "$ERR"; fi
for ev in PostToolUse UserPromptSubmit PreCompact Stop SubagentStop SubagentStart SessionStart SessionEnd Notification; do
  run_old "$ev"
  if [ "$RC" -eq 0 ] && printf '%s' "$ERR" | grep 'hq-hook not found' >/dev/null; then ok "no hq-hook: $ev reports the problem without trapping the turn"; else bad "no hq-hook: $ev reports and exits 0 (rc=$RC)" "$ERR"; fi
done

# 5. An hq-hook that is present but not executable counts as missing.
install_engine app allow; chmod -x "$BIN/hq-hook.app/Contents/MacOS/hq-hook"
run_old PreToolUse
[ "$RC" -eq 2 ] && ok "a non-executable hq-hook fails closed" || bad "non-executable hq-hook fails closed (rc=$RC)" "$ERR"

# 6. An empty unlabeled invocation warns and proceeds.
install_engine app allow
OUT="$(HOME="$H" CLAUDE_PROJECT_DIR="$HQ" bash "$HQ/.claude/hooks/master-hook.sh" </dev/null 2>"$TMP/err")"; RC=$?
[ "$RC" -eq 0 ] && grep -q 'without an event name' "$TMP/err" && ok "empty unlabeled event warns and proceeds" || bad "empty unlabeled event (rc=$RC)" "$(cat "$TMP/err")"

# 7. Re-entry: an hq-hook that runs master-hook.sh again (as an engine path that
#    still honours a settings entry naming it would) gets a fail-closed answer,
#    not a loop. The stand-in engine calls the stub once and reports what it got.
rm -rf "$H/.hq"; mkdir -p "$BIN/hq-hook.app/Contents/MacOS"
cat > "$BIN/hq-hook.app/Contents/MacOS/hq-hook" <<SH
#!/bin/bash
# Depth cap so a stub without the guard fails this test instead of looping forever.
d=\$(( \${STANDIN_DEPTH:-0} + 1 )); export STANDIN_DEPTH=\$d
[ "\$d" -gt 3 ] && { echo "looped" >> "$TMP/reentry"; exit 99; }
[ "\${HQ_MASTER_HOOK_STUB:-}" = 1 ] && echo "guard-set" >> "$TMP/reentry"
bash "$HQ/.claude/hooks/master-hook.sh" "\$4" </dev/null 2>>"$TMP/reentry"
echo "inner-rc=\$?" >> "$TMP/reentry"
exit 2
SH
chmod +x "$BIN/hq-hook.app/Contents/MacOS/hq-hook"
for ev in PreToolUse Stop; do
  rm -f "$TMP/reentry"
  run_old "$ev"
  want=2; [ "$ev" = Stop ] && want=0
  if grep -q guard-set "$TMP/reentry" && grep -q 'stub re-entered' "$TMP/reentry" && grep -q "inner-rc=$want" "$TMP/reentry" && ! grep -q looped "$TMP/reentry"; then ok "re-entry on $ev stops at the stub (inner exit $want), no loop"; else bad "re-entry guard on $ev" "$(cat "$TMP/reentry" 2>/dev/null)"; fi
done
# A session whose own environment happens to carry the marker fails closed, never open.
install_engine app allow
rm -f "$TMP/args"
OUT="$(printf '{}' | HOME="$H" CLAUDE_PROJECT_DIR="$HQ" HQ_MASTER_HOOK_STUB=1 sh -c "$OLD_CMD PreToolUse" 2>"$TMP/err")"; RC=$?
[ "$RC" -eq 2 ] && [ ! -e "$TMP/args" ] && ok "a pre-set marker fails closed without calling hq-hook" || bad "pre-set marker fails closed (rc=$RC)" "$(cat "$TMP/err")"

# 8. Another harness (a fleet or Codex adapter that runs master-hook.sh and reads only a
#    non-zero exit as a refusal) gets a fail-closed exit 2, never the Claude-shaped
#    exit-0 answer, even when the engine would allow. hq-hook is not called.
install_engine app allow
rm -f "$TMP/args"
OUT="$(printf '{}' | HOME="$H" CLAUDE_PROJECT_DIR="$HQ" HQ_HARNESS=codex sh -c "$OLD_CMD PreToolUse" 2>"$TMP/err")"; RC=$?
if [ "$RC" -eq 0 ] && [ "$(cat "$TMP/args" 2>/dev/null)" = "run --host codex PreToolUse --hq-root $HQ_REAL" ]; then ok "HQ_HARNESS=codex reaches hq-hook as the codex host and an allow passes"; else bad "HQ_HARNESS=codex reaches hq-hook as codex (rc=$RC)" "$(cat "$TMP/args" 2>/dev/null) $(cat "$TMP/err")"; fi
install_engine app block
OUT="$(printf '{}' | HOME="$H" CLAUDE_PROJECT_DIR="$HQ" HQ_HARNESS=codex sh -c "$OLD_CMD PreToolUse" 2>"$TMP/err")"; RC=$?
if [ "$RC" -eq 2 ] && grep -q 'engine says no' "$TMP/err"; then ok "HQ_HARNESS=codex: the engine's block reaches the adapter as exit 2"; else bad "HQ_HARNESS=codex engine block (rc=$RC)" "$(cat "$TMP/err")"; fi
rm -rf "$H/.hq"
OUT="$(printf '{}' | HOME="$H" CLAUDE_PROJECT_DIR="$HQ" HQ_HARNESS=codex sh -c "$OLD_CMD PreToolUse" 2>"$TMP/err")"; RC=$?
if [ "$RC" -eq 2 ] && grep -q 'hq-hook not found' "$TMP/err"; then ok "HQ_HARNESS=codex with no hq-hook fails closed"; else bad "HQ_HARNESS=codex with no hq-hook (rc=$RC)" "$(cat "$TMP/err")"; fi
install_engine app allow
for harness in fleet-local grok; do
  rm -f "$TMP/args"
  OUT="$(printf '{}' | HOME="$H" CLAUDE_PROJECT_DIR="$HQ" HQ_HARNESS="$harness" sh -c "$OLD_CMD PreToolUse" 2>"$TMP/err")"; RC=$?
  if [ "$RC" -eq 2 ] && [ ! -e "$TMP/args" ] && grep -q 'serves Claude Code and Codex callers only' "$TMP/err"; then ok "HQ_HARNESS=$harness fails closed without calling hq-hook"; else bad "HQ_HARNESS=$harness fails closed (rc=$RC)" "$(cat "$TMP/err")"; fi
done
rm -f "$TMP/args"
OUT="$(printf '{}' | HOME="$H" CLAUDE_PROJECT_DIR="$HQ" HQ_HARNESS=claude sh -c "$OLD_CMD PreToolUse" 2>"$TMP/err")"; RC=$?
[ "$RC" -eq 0 ] && [ -e "$TMP/args" ] && ok "HQ_HARNESS=claude still reaches hq-hook" || bad "HQ_HARNESS=claude reaches hq-hook (rc=$RC)" "$(cat "$TMP/err")"

# 9. The shipped settings call hq-hook directly, so new sessions never need the stub.
n="$(grep -c 'master-hook' "$ROOT/.claude/settings.json")"
[ "$n" = 0 ] && ok "shipped settings do not call master-hook.sh" || bad "shipped settings still call master-hook.sh ($n lines)"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
