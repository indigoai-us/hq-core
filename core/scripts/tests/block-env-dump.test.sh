#!/usr/bin/env bash
# hq-core: public
# Regression for DEF-026: block-env-dump.sh must fire on the live PreToolUse
# path (hook-gate + master-hook) under every profile, not only when invoked
# directly. Token-shaped strings, if any, are assembled from fragments.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
HOOK="$ROOT/.claude/hooks/block-env-dump.sh"
GATE="$ROOT/.claude/hooks/hook-gate.sh"
MASTER="$ROOT/core/scripts/tests/fixtures/us027-retired/.claude/hooks/master-hook.sh"
CURSOR_RULE="$ROOT/.cursor/rules/hq.mdc"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq unavailable" >&2; exit 0; }
[ -f "$HOOK" ] || { echo "FAIL: missing $HOOK" >&2; exit 1; }
[ -f "$GATE" ] || { echo "FAIL: missing $GATE" >&2; exit 1; }
[ -f "$MASTER" ] || { echo "FAIL: missing $MASTER" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/block-env-dump.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

payload() {
  jq -nc --arg c "$1" --arg root "$ROOT" \
    '{session_id:"block-env-dump-test",hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$root,tool_input:{command:$c}}'
}

run_hook() { # cmd -> rc
  local rc=0
  payload "$1" | bash "$HOOK" >/dev/null 2>"$TMP/err" || rc=$?
  printf '%s' "$rc"
}

expect_hook() {
  local want="$1" desc="$2" cmd="$3"
  local got
  got="$(run_hook "$cmd")"
  if [ "$got" = "$want" ]; then
    ok "$desc"
  else
    bad "$desc (want $want got $got; err=$(tr '\n' ' ' < "$TMP/err"))"
  fi
}

echo "[1] hook body: dumps block, allowed forms pass"
expect_hook 2 "bare printenv blocks" "printenv"
expect_hook 2 "bare env blocks" "env"
expect_hook 2 "env piped to grep -c blocks" "env | grep -c ."
expect_hook 2 "printenv piped blocks" "printenv | wc -l"
expect_hook 2 "set with no args blocks" "set"
expect_hook 2 "export -p blocks" "export -p"
expect_hook 2 "declare -x dump blocks" "declare -x"
expect_hook 2 "cat /proc/self/environ blocks" "cat /proc/self/environ"
# feedback_ca842a26: a dump written to disk is still a dump. Every shape that
# captures the output somewhere other than chat must block the same way.
expect_hook 2 "env redirected to a file blocks" "env > /tmp/dump.txt"
expect_hook 2 "printenv appended to a file blocks" "printenv >> /tmp/dump.txt"
expect_hook 2 "env with stderr redirect then file blocks" "env 2>/dev/null > /tmp/dump.txt"
expect_hook 2 "env with &> redirect blocks" "env &> /tmp/dump.txt"
expect_hook 2 "env tee'd to a file blocks" "env | tee /tmp/dump.txt"
expect_hook 2 "printenv tee'd inside a compound command blocks" "cd /tmp && printenv | tee dump.txt"
expect_hook 2 "env in command substitution blocks" "x=\$(env); echo done"
expect_hook 2 "env in backticks blocks" "x=\`env\`"
expect_hook 2 "env in a subshell redirected blocks" "(env) > /tmp/dump.txt"
expect_hook 2 "set redirected to a file blocks" "set > /tmp/dump.txt"
expect_hook 2 "export -p redirected blocks" "export -p > /tmp/dump.txt"
expect_hook 2 "declare -x redirected blocks" "declare -x > /tmp/dump.txt"
expect_hook 2 "cat /proc/self/environ redirected blocks" "cat /proc/self/environ > /tmp/dump.txt"
expect_hook 2 "absolute printenv redirected blocks" "/usr/bin/printenv > /tmp/dump.txt"
# A closing paren or backtick after a dump word in PROSE is not a capture.
# v15.0.149 blocked these (feedback follow-up); the opener must sit directly
# before the dump word for it to count.
expect_hook 0 "prose '(dev env)' in a commit message allowed" "git commit -m 'switch to (dev env)'"
expect_hook 0 "prose 'identity set)' in a heredoc allowed" "cat > /tmp/brief.md <<'B'
run it once with no identity, once with identity set) and record it
B"
expect_hook 0 "prose 'set)' after a word allowed" "echo 'options (once set) stay'"
expect_hook 0 "printenv NAME in command substitution allowed" "x=\$(printenv HOME); echo \$x"
expect_hook 0 "env assignment form in command substitution allowed" "x=\$(env FOO=bar ls)"
expect_hook 2 "printenv in command substitution with flags blocks" "x=\$(printenv -0)"
expect_hook 0 "printenv HOME redirected allowed" "printenv HOME > /tmp/home.txt"
expect_hook 0 "env assignment form redirected allowed" "env FOO=bar ls > /tmp/ls.txt"
expect_hook 0 "printenv HOME allowed" "printenv HOME"
expect_hook 0 "env VAR=x cmd allowed" "env FOO=bar ls"
expect_hook 0 "benign ls allowed" "ls"
expect_hook 0 "set -e allowed" "set -euo pipefail"
expect_hook 0 "export assignment allowed" "export FOO=bar"
expect_hook 0 "unrelated tool ignored" "true"

# feedback_2a6a39c7: a HOME-based CLI piped to grep whose pattern is a dump
# word is a search, not a dump.
expect_hook 0 "HOME binary piped to grep env allowed" "\$HOME/.local/bin/ads create:preview --id 1 | grep env"
expect_hook 0 "HOME binary piped to grep -i set allowed" "\"\$HOME/.local/bin/ads\" create:preview 2>&1 | grep -i set"
expect_hook 0 "tilde binary piped to rg printenv allowed" "~/bin/ads create:preview | rg printenv"
expect_hook 0 "grep -E with env alternative allowed" "\$HOME/bin/ads create:preview | grep -E 'url|env'"
expect_hook 0 "absolute grep with env pattern allowed" "\$HOME/bin/ads create:preview | /usr/bin/grep -c env"
expect_hook 0 "HOME binary with --env option piped to grep allowed" "\$HOME/bin/ads create:preview --env prod | grep url"
# Real dumps around a grep stay blocked.
expect_hook 2 "env piped into grep still blocks" "env | grep env"
expect_hook 2 "printenv piped into grep still blocks" "\$HOME/bin/ads x; printenv | grep -i token"
expect_hook 2 "env after a grep segment still blocks" "grep env file.txt; env"
expect_hook 2 "env capture as a grep operand still blocks" "grep foo \$(env)"
expect_hook 2 "env backtick capture as a grep operand still blocks" "grep foo \`env\`"
expect_hook 2 "set after grep in an and-list still blocks" "grep -q x f && set > /tmp/dump.txt"

# Non-Bash payload must fail open (registration is not the only scope boundary).
rc=0
jq -nc '{tool_name:"Read",tool_input:{file_path:"/tmp/x"}}' \
  | bash "$HOOK" >/dev/null 2>"$TMP/err" || rc=$?
[ "$rc" = "0" ] && ok "non-Bash tool is ignored" || bad "non-Bash tool want 0 got $rc"

# feedback a6435e4f: a quoted grep pattern is one word, so an alternation
# that names env or set is a pattern, not a dump. A document whose name holds
# `.env` is prose. Real dumps and real env files still block.
expect_hook 0 "a6435e4f grep -E alternation with env passes" 'grep -rilE "stripe|env|secret" companies/co-a'
expect_hook 0 "a6435e4f single-quoted alternation with set passes" "grep -ril 'token|set|key' companies/co-a | head -20"
expect_hook 0 "a6435e4f find piped to grep env passes" "find companies/co-a -name '*.md' | xargs grep -l \"env\""
expect_hook 0 "a6435e4f cat of an .env.md policy passes" "cat companies/co-a/policies/aws.env.md"
expect_hook 0 "a6435e4f cat of a notes.env.txt passes" "cat companies/co-a/notes.env.txt"
expect_hook 2 "a6435e4f grep then a real env dump blocks" "grep -ril foo companies/co-a; env"
expect_hook 2 "a6435e4f grep over a quoted env capture blocks" 'grep -c . "$(env)"'
# #1512 review (shawon-majid): an escaped quote cannot open a fake quoted
# grep operand that hides a real dump, and a .env word with an expansion is
# not dropped as prose.
expect_hook 2 "1512 escaped double quote hides env" 'grep a\"b; env; echo \"'
expect_hook 2 "1512 escaped single quote hides printenv" "grep a\\'b; printenv; echo \\'"
expect_hook 2 "1512 escaped quote operand hides env pipe" 'grep x \"; env | head -50; \"'
expect_hook 2 "1512 rg escaped quote hides env" 'rg a\"b; env; echo \"'
expect_hook 2 "1512 escaped quote with && printenv" 'grep a\"b && printenv && echo \"'
expect_hook 2 "1512 cat .env\$IFS.md reads .env" 'cat .env$IFS.md'
expect_hook 2 "1512 cat .env\${IFS}notes.md reads .env" 'cat .env${IFS}notes.md'
expect_hook 2 "1512 cat .env\$IFS.txt reads .env" 'cat .env$IFS.txt'
expect_hook 0 "1512 escaped space in a grep pattern passes" 'grep a\ b x.txt'
expect_hook 0 "1512 escaped quote inside a quoted pattern passes" 'grep "a\"b" x.txt'
expect_hook 2 "a6435e4f quoted alternation then printenv blocks" "grep -ril 'a|env' companies/co-a | printenv"
expect_hook 2 "a6435e4f cat .env still blocks" "cat companies/co-a/settings/.env"
expect_hook 2 "a6435e4f cat .env.local still blocks" "cat companies/co-a/x.env.local"
expect_hook 2 "a6435e4f cat prod.env still blocks" "cat companies/co-a/prod.env"
expect_hook 2 "a6435e4f cat .env next to a doc still blocks" "cat companies/co-a/aws.env.md companies/co-a/.env"

echo "[2] hook-gate: every profile blocks printenv and allows ls / printenv HOME"
for p in minimal standard strict; do
  for case_spec in "printenv:2" "env > /tmp/dump.txt:2" "env | tee /tmp/dump.txt:2" "ls:0" "printenv HOME:0"; do
    cmd="${case_spec%:*}"; want="${case_spec##*:}"
    rc=0
    payload "$cmd" \
      | HQ_HOOK_PROFILE="$p" HQ_HOOK_TIMEOUT_SENTRY=0 CLAUDE_PROJECT_DIR="$ROOT" \
        bash "$GATE" block-env-dump "$HOOK" >/dev/null 2>"$TMP/err" || rc=$?
    if [ "$rc" = "$want" ]; then
      ok "hook-gate profile=$p cmd=$(printf '%s' "$cmd" | tr ' ' _) rc=$rc"
    else
      bad "hook-gate profile=$p cmd=$cmd want $want got $rc err=$(tr '\n' ' ' < "$TMP/err")"
    fi
  done
done

echo "[3] master-hook PreToolUse: every profile blocks printenv and allows ls / printenv HOME"
export CLAUDE_PROJECT_DIR="$ROOT"
export HQ_HOOK_TIMEOUT_SENTRY=0
export HQ_ALLOW_HQ_WORKTREE=1
for p in minimal standard strict; do
  for case_spec in "printenv:2" "env > /tmp/dump.txt:2" "env | tee /tmp/dump.txt:2" "ls:0" "printenv HOME:0"; do
    cmd="${case_spec%:*}"; want="${case_spec##*:}"
    rc=0
    payload "$cmd" \
      | HQ_HOOK_PROFILE="$p" bash "$MASTER" PreToolUse >/dev/null 2>"$TMP/err" || rc=$?
    if [ "$rc" = "$want" ]; then
      ok "master-hook profile=$p cmd=$(printf '%s' "$cmd" | tr ' ' _) rc=$rc"
    else
      bad "master-hook profile=$p cmd=$cmd want $want got $rc err=$(tr '\n' ' ' < "$TMP/err")"
    fi
  done
done

echo "[4] Cursor scaffold (DEF-002)"
if [ -f "$CURSOR_RULE" ] && grep -q '.claude/CLAUDE.md' "$CURSOR_RULE"; then
  ok ".cursor/rules/hq.mdc references .claude/CLAUDE.md"
else
  bad "missing or incomplete Cursor rule at $CURSOR_RULE"
fi
if grep -Fqx '    - .cursor/' "$ROOT/core/core.yaml"; then
  ok "core.yaml locked includes .cursor/"
else
  bad "core.yaml locked list missing .cursor/"
fi
if grep -Fqx '    - .cursor' "$ROOT/core/core.yaml"; then
  ok "core.yaml replace_from_staging includes .cursor"
else
  bad "core.yaml replace_from_staging missing .cursor"
fi

if [ "$fail" -eq 0 ]; then
  echo "ALL PASS: block-env-dump ($pass)"
  exit 0
fi
echo "FAILURES: block-env-dump ($fail failed, $pass passed)" >&2
exit 1
