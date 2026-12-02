#!/usr/bin/env bash
# hq-core: public
# Regression tests for .claude/hooks/mandatory-scope-authorizer.sh
# Part 1 of 2; part 2 is mandatory-scope-authorizer-feedback-shapes.test.sh.

set -euo pipefail

. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/mandatory-scope-authorizer-lib.sh"
# Consecutive cases of these helpers run side by side (scope_case in the lib).
scope_case_register scope_112_case scope_110_case

echo "[1] bound indigo blocks cross-company Read"
install_fixture "indigo"
payload='{"tool_name":"Read","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/otherco/settings/foo.yaml"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected exit 2 for cross-company read, got $rc"
grep -q "Cross-company scope violation" "$TMP/err.txt" || fail "missing block message"

# Capability files are single JSON objects, never jq input streams.
for stream_case in malformed-alone malformed-first malformed-last valid-first valid-last truncated-suffix malformed-json-alone; do
  install_fixture "indigo"
  bad='{"session_id":"sess-bound","company_slug":"indigo","company_slugs":["indigo",3]}'
  own='{"session_id":"sess-bound","company_slug":"indigo"}'
  foreign='{"session_id":"sess-bound","company_slug":"otherco"}'
  case "$stream_case" in
    malformed-alone) printf '%s\n' "$bad" ;;
    malformed-first) printf '%s\n' "$bad" "$foreign" ;;
    malformed-last) printf '%s\n' "$foreign" "$bad" ;;
    valid-first) printf '%s\n' "$own" "$foreign" ;;
    valid-last) printf '%s\n' "$foreign" "$own" ;;
    truncated-suffix) printf '%s\n' "$foreign" '{' ;;
    malformed-json-alone) printf '%s\n' '{' ;;
  esac > "$TMP/workspace/sessions/sess-bound/scope-capability.json"
  payload='{"tool_name":"Read","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"companies/otherco/settings/foo.yaml"}}'
  rc="$(run_hook "$payload")"
  expect_exit 2 "$rc" "capability-$stream_case"
  inherited="$(session_scope_read_companies "$TMP" sess-bound)"
  [ -z "$inherited" ] || fail "capability-$stream_case granted inherited scope"
done
install_fixture "indigo"

echo "[2] bound indigo allows same-company, core, personal, manifest"
for rel in \
  "companies/indigo/settings/foo.yaml" \
  "core/docs/readme.md" \
  "personal/note.md" \
  "companies/manifest.yaml"; do
  payload='{"tool_name":"Read","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/'"$rel"'"}}'
  rc="$(run_hook "$payload")"
  [ "$rc" = "0" ] || fail "expected allow for $rel, got $rc"
done

echo "[3] unbound session blocks companies/* except manifest and _template"
install_fixture ""
payload='{"tool_name":"Read","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected exit 2 for unbound company read, got $rc"
grep -Fq 'hq-session.sh set company_slug' "$TMP/err.txt" || fail "unbound session denial should explain how to bind a company"
grep -qi 'Write tool' "$TMP/err.txt" || fail "unbound session denial should direct data-file writes to the Write tool"

payload='{"tool_name":"Read","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/_template/readme.md"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "0" ] || fail "expected allow for _template, got $rc"

payload='{"tool_name":"Read","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/manifest.yaml"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "0" ] || fail "expected allow for manifest, got $rc"

echo "[4] Bash blocks embedded cross-company path"
install_fixture "indigo"
payload='{"tool_name":"Bash","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"command":"cat companies/otherco/settings/secrets.yaml"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected exit 2 for bash cross-company, got $rc"
grep -qi 'Write tool' "$TMP/err.txt" || fail "bound wrong-company denial should direct data-file writes to the Write tool"

echo "[5] Bash allows a literal same-company path with an unrelated expansion"
install_fixture "indigo"
payload='{"tool_name":"Bash","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"command":"project_dir=/srv/hq; printf '%s\\n' \"$project_dir\"; cat companies/indigo/settings/x"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "0" ] || fail "expected allow for literal same-company path with unrelated expansion, got $rc"

echo "[6] Bash blocks an unresolved company variable fail-closed"
install_fixture "indigo"
payload='{"tool_name":"Bash","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"command":"co=otherco; cat companies/$co/settings/x"}}'
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "unresolved company variable fails closed"
grep -qi 'Write tool' "$TMP/err.txt" || fail "shell-expanded company path denial should direct data-file writes to the Write tool"

echo "[7] Bash blocks expansion in the remainder of a company path"
install_fixture "indigo"
payload='{"tool_name":"Bash","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"command":"p=../../otherco/settings/secret.yaml; cat companies/indigo/$p"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected block for an expansion in a company path, got $rc"

echo "[7b] Bash follows a for-loop variable with literal values inside a quoted bound-company path"
install_fixture "indigo"
payload='{"tool_name":"Bash","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"command":"for f in a b c; do cat \"companies/indigo/settings/$f.yaml\"; done"}}'
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "literal for-loop variable in a quoted bound-company path is allowed"
payload='{"tool_name":"Bash","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"command":"for f in otherco; do cat \"companies/$f/settings/x.yaml\"; done"}}'
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "literal for-loop variable naming a foreign company is blocked"
payload='{"tool_name":"Bash","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"command":"for f in $(ls); do cat \"companies/indigo/settings/$f\"; done"}}'
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "for-loop over a command substitution stays blocked"

echo "[8] Bash blocks a line-continued foreign company variable"
install_fixture "indigo"
command=$'co=otherco; cat companies/\\\n$co/settings/x'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name: "Bash", session_id: "sess-bound", cwd: $cwd, tool_input: {command: $command}}')"
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected block for line-continued foreign company variable, got $rc"

echo "[9] Bash blocks normalized company traversal"
install_fixture "indigo"
command=$'cat companies/in\\\ndigo/../otherco/secret.txt'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name: "Bash", session_id: "sess-bound", cwd: $cwd, tool_input: {command: $command}}')"
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected block for normalized traversal into another company, got $rc"

echo "[10] Bash blocks backtick expansion in a company path"
install_fixture "indigo"
command='cat companies/indigo/`printf ../otherco/secret.txt`'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name: "Bash", session_id: "sess-bound", cwd: $cwd, tool_input: {command: $command}}')"
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected block for backtick expansion in a company path, got $rc"

echo "[11] Bash allows an attached redirection after a literal company path"
install_fixture "indigo"
command='tmp=/tmp/hq-out; cat companies/indigo/settings/x>$tmp'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" '{tool_name: "Bash", session_id: "sess-bound", cwd: $cwd, tool_input: {command: $command}}')"
rc="$(run_hook "$payload")"
[ "$rc" = "0" ] || fail "expected allow for an attached redirection, got $rc"

echo "[12] Bash allows a literal dollar in a single-quoted company path"
install_fixture "indigo"
command="cat 'companies/indigo/settings/\$schema.json'"
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" '{tool_name: "Bash", session_id: "sess-bound", cwd: $cwd, tool_input: {command: $command}}')"
rc="$(run_hook "$payload")"
[ "$rc" = "0" ] || fail "expected allow for a literal dollar in a single-quoted company path, got $rc"

echo "[13] Bash allows an escaped literal dollar in a company path"
install_fixture "indigo"
command='cat companies/indigo/settings/\$schema.json'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" '{tool_name: "Bash", session_id: "sess-bound", cwd: $cwd, tool_input: {command: $command}}')"
rc="$(run_hook "$payload")"
[ "$rc" = "0" ] || fail "expected allow for an escaped literal dollar in a company path, got $rc"

echo "[14] Read follows symlink target for company scope"
install_fixture "indigo"
mkdir -p "$TMP/companies/indigo/settings"
touch "$TMP/companies/otherco/settings/foo.yaml"
ln -sfn "$TMP/companies/otherco/settings/foo.yaml" "$TMP/companies/indigo/settings/otherco-link.yaml"
payload='{"tool_name":"Read","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/otherco-link.yaml"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected exit 2 for symlink into other company, got $rc"

echo "[15] binding the session that actually fired the hook unblocks it"
# End-to-end guard against the wrong-session bind: workspace/sessions/.current
# names a DIFFERENT session (sess-bound, e.g. one that fired a hook more
# recently), while the tool call under test comes from sess-live. Running
# `hq-session.sh set company_slug` from sess-live's process must bind sess-live
# — under the old .current-based resolution it bound sess-bound instead,
# reported success, and sess-live stayed blocked forever.
install_fixture ""
cp "$ROOT/core/scripts/hq-session.sh" "$TMP/core/scripts/"
chmod +x "$TMP/core/scripts/hq-session.sh"

read_payload='{"tool_name":"Read","session_id":"sess-live","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
rc="$(run_hook "$read_payload")"
[ "$rc" = "2" ] || fail "expected exit 2 before binding sess-live, got $rc"
grep -q "Session: sess-live" "$TMP/err.txt" || fail "block message must name the blocked session"

# Pin the fixture as the HQ root. hq-session.sh resolves it as
# ${HQ_ROOT:-${CLAUDE_PROJECT_DIR:-<its own path>}}, and a developer running this
# suite from inside a Claude session inherits CLAUDE_PROJECT_DIR pointing at the
# REAL checkout — so the bind landed in the developer's own workspace/sessions/
# and this case failed with "bind did not mint a capability". CI sets neither
# variable and fell through to the script's path, which is why it only ever
# failed locally. Pinning both makes the fixture authoritative either way, and
# stops the suite writing a company binding into a real tree.
env -u HQ_SESSION_ID -u CLAUDE_SESSION_ID -u CODEX_SESSION_ID -u CODEX_THREAD_ID \
  HQ_ROOT="$TMP" CLAUDE_PROJECT_DIR="$TMP" \
  CLAUDE_CODE_SESSION_ID=sess-live \
  bash "$TMP/core/scripts/hq-session.sh" set company_slug indigo >/dev/null

[ -f "$TMP/workspace/sessions/sess-live/scope-capability.json" ] \
  || fail "bind did not mint a capability for the live session"
if [ -f "$TMP/workspace/sessions/sess-bound/scope-capability.json" ]; then
  fail "bind leaked into the .current session"
fi

rc="$(run_hook "$read_payload")"
[ "$rc" = "0" ] || fail "expected allow after binding sess-live, got $rc"

# The .current session must still be unbound, and still blocked.
payload='{"tool_name":"Read","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected the unrelated .current session to stay unbound, got $rc"

echo "[16] Bash allows manifest mentions and placeholder company segments"
install_fixture "indigo"
for command in \
  'cat companies/manifest.yaml' \
  'printf %s companies/${co}/settings/x' \
  'cat companies/(shell-expanded)/settings/x'; do
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
    '{tool_name: "Bash", session_id: "sess-bound", cwd: $cwd, tool_input: {command: $command}}')"
  rc="$(run_hook "$payload")"
  [ "$rc" = "0" ] || fail "expected allow for $command, got $rc"
done

echo "[17] Bash still blocks a literal, existing cross-company target"
install_fixture "indigo"
payload='{"tool_name":"Bash","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"command":"cat companies/otherco/settings/secret.yaml"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected block for literal otherco path, got $rc"


echo "[18] a call with NO identifiable session is denied, not guessed"
# Fail closed. Test [15] guards the WRITE side of the .current problem (a bind
# landing on someone else's session); this guards the READ side. The hook used
# to fall back to workspace/sessions/.current to decide authorization, so an
# agent the host could not name inherited whatever binding that global pointer
# happened to hold.
install_fixture "indigo"
scoped_payload='{"tool_name":"Read","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
run_hook_env() { # run_hook_env <payload> [env assignments...]
  local pl="$1"; shift
  local rc=0
  : > "$TMP/err.txt"
  printf '%s' "$pl" | env -u HQ_SESSION_ID -u CLAUDE_SESSION_ID -u CLAUDE_CODE_SESSION_ID \
    -u CODEX_SESSION_ID -u CODEX_THREAD_ID "$@" \
    bash "$TMP/.claude/hooks/mandatory-scope-authorizer.sh" 2>"$TMP/err.txt" || rc=$?
  printf '%s' "$rc"
}

rc="$(run_hook_env "$scoped_payload" HQ_TEST_MARKER=1)"
[ "$rc" = "2" ] || fail "expected exit 2 for an unidentifiable session, got '$rc'"
grep -q "NO session id" "$TMP/err.txt" || fail "message must say the call carries no session id"
if grep -Fq 'hq-session.sh set company_slug' "$TMP/err.txt"; then
  fail "unidentifiable session denial must not suggest binding a company"
fi

echo "[19] .current is never consulted for an authorization decision"
# The fixture binds sess-bound AND points .current at it. A call carrying no
# session id must still be denied: .current names whichever session fired a hook
# most recently, which is not the caller. Before this fix the same call was
# ALLOWED, and an unbound spawned agent read another tenant's files that way
# (observed 2026-08-19 on HQ 15.0.98, reproduced 2/2).
grep -qx 'sess-bound' "$TMP/workspace/sessions/.current" \
  || fail "fixture precondition: .current must name the bound session"
[ -f "$TMP/workspace/sessions/sess-bound/scope-capability.json" ] \
  || fail "fixture precondition: the .current session must be bound"
rc="$(run_hook_env "$scoped_payload" HQ_TEST_MARKER=1)"
[ "$rc" = "2" ] || fail "expected exit 2 — .current must not authorize a call, got '$rc'"

echo "[20] an ambient session id in the environment does not authorize either"
# This assertion was inverted during review of this change. An earlier revision
# accepted the environment as a fallback identity, reasoning that the host
# exports it per process. It does — but a SPAWNED agent inherits its parent's
# value, which core/scripts/tests/hq-agent-session-hooks.test.sh case 7 documents
# and tests ("An agent session spawned from inside another session inherits that
# parent's session id"). Trusting it would authorize a payload-less child against
# its PARENT's tenant: the same cross-session failure this change closes, by a
# different route. Payload identity only.
rc="$(run_hook_env "$scoped_payload" HQ_SESSION_ID=sess-bound)"
[ "$rc" = "2" ] || fail "expected exit 2 — an ambient env id must not authorize, got '$rc'"
grep -q "NO session id" "$TMP/err.txt" || fail "message must still name the missing payload identity"

echo "[22] a child cannot inherit its parent's tenant through the environment"
# The reviewer's scenario, end to end: a payload-less child spawned from a bound
# parent inherits that parent's session id in every session variable the host
# sets. None of them may grant the child the parent's company.
for var in HQ_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CODEX_SESSION_ID CODEX_THREAD_ID; do
  rc="$(run_hook_env "$scoped_payload" "$var=sess-bound")"
  [ "$rc" = "2" ] || fail "expected exit 2 with inherited $var, got '$rc'"
done

echo "[21] an identified but unbound session is still denied (unchanged)"
unbound_payload='{"tool_name":"Read","session_id":"sess-live","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
rc="$(run_hook_env "$unbound_payload" HQ_TEST_MARKER=1)"
[ "$rc" = "2" ] || fail "expected exit 2 for an identified but unbound session, got '$rc'"
grep -q "no company_slug bound" "$TMP/err.txt" || fail "unbound session keeps its own message"

echo "[19] opaque case-sensitive company IDs bind exactly and keep cross-company blocking"
install_fixture "cmp_FIXTURE"
payload='{"tool_name":"Read","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/cmp_FIXTURE/settings/foo.yaml"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "0" ] || fail "expected allow for the exact opaque company ID, got $rc"
payload='{"tool_name":"Read","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/cmp_OTHER/settings/foo.yaml"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected block for a different opaque company ID, got $rc"


echo "[23] a continuation inside single quotes is stripped too — deliberately conservative"
# Raised in review of this change: bash does NOT treat a backslash-newline inside
# single quotes as a line continuation, it keeps both characters. The strip here
# is unconditional, so a quoted literal whose JOINED form looks like a
# cross-tenant path is denied even though the command touches no file.
#
# That is accepted, not overlooked. Making the strip quote-aware means a second
# quote-state walk of arbitrary shell text, and an error in THAT direction —
# failing to strip a real continuation — reopens the traversal this case exists
# to stop ([9]). The current error direction is a clear denial on an obscure
# input; the alternative risks a silent bypass. The three cases below pin all of
# it, so a future quote-aware rewrite has to keep [9] and the third case intact.
install_fixture "indigo"

quoted_cross='printf '"'"'companies/in\
digo/../otherco/x'"'"''
payload="$(jq -cn --arg cwd "$TMP" --arg command "$quoted_cross" \
  '{tool_name: "Bash", session_id: "sess-bound", cwd: $cwd, tool_input: {command: $command}}')"
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected the conservative block for a quoted cross-tenant literal, got $rc"

quoted_same='printf '"'"'companies/in\
digo/notes.txt'"'"''
payload="$(jq -cn --arg cwd "$TMP" --arg command "$quoted_same" \
  '{tool_name: "Bash", session_id: "sess-bound", cwd: $cwd, tool_input: {command: $command}}')"
rc="$(run_hook "$payload")"
[ "$rc" = "0" ] || fail "a quoted literal joining to an in-tenant path must stay allowed, got $rc"

echo "[24] bound indigo blocks cross-company Write / Edit / MultiEdit / NotebookEdit"
install_fixture "indigo"
for tool in Write Edit MultiEdit; do
  payload='{"tool_name":"'"$tool"'","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/otherco/settings/foo.yaml","content":"x","old_string":"a","new_string":"b","edits":[]}}'
  rc="$(run_hook "$payload")"
  [ "$rc" = "2" ] || fail "expected exit 2 for cross-company $tool, got $rc"
  grep -q "Cross-company scope violation" "$TMP/err.txt" || fail "missing block message for $tool"
done
payload='{"tool_name":"NotebookEdit","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"notebook_path":"'"$TMP"'/companies/otherco/settings/n.ipynb","new_source":"x"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected exit 2 for cross-company NotebookEdit, got $rc"

echo "[25] bound indigo allows same-company, core, personal writes"
for rel in "companies/indigo/settings/foo.yaml" "core/docs/readme.md" "personal/note.md"; do
  payload='{"tool_name":"Write","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/'"$rel"'","content":"x"}}'
  rc="$(run_hook "$payload")"
  [ "$rc" = "0" ] || fail "expected exit 0 for Write $rel, got $rc"
done

echo "[26] unbound session blocks Write under companies/*"
install_fixture ""
payload='{"tool_name":"Write","session_id":"sess-bound","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml","content":"x"}}'
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected exit 2 for unbound Write, got $rc"

echo "[27] a symlinked HQ root keeps absolute Read paths in tenant scope"
install_fixture "indigo"
ROOT_ALIAS="$TMP/logical-root"
ln -s "$TMP" "$ROOT_ALIAS"
run_hook_from_root_alias() {
  local payload="$1"
  local rc=0
  : > "$TMP/err.txt"
  printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$ROOT_ALIAS" bash "$ROOT_ALIAS/.claude/hooks/mandatory-scope-authorizer.sh" 2>"$TMP/err.txt" || rc=$?
  printf '%s' "$rc"
}
payload="$(jq -cn --arg path "$ROOT_ALIAS/companies/otherco/settings/secret.yaml" --arg cwd "$ROOT_ALIAS" \
  '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:$path}}')"
rc="$(run_hook_from_root_alias "$payload")"
[ "$rc" = "2" ] || fail "expected cross-company Read through symlinked root to block, got $rc"
grep -q "Cross-company scope violation" "$TMP/err.txt" || fail "missing block message for symlinked root Read"

payload="$(jq -cn --arg path "$ROOT_ALIAS/companies/indigo/settings/foo.yaml" --arg cwd "$ROOT_ALIAS" \
  '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:$path}}')"
rc="$(run_hook_from_root_alias "$payload")"
[ "$rc" = "0" ] || fail "expected same-company Read through symlinked root to allow, got $rc"

ln -s "$TMP/companies/otherco/settings/.keep" "$TMP/companies/indigo/settings/cross-company-link"
payload="$(jq -cn --arg path "$ROOT_ALIAS/companies/indigo/settings/cross-company-link" --arg cwd "$ROOT_ALIAS" \
  '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:$path}}')"
rc="$(run_hook_from_root_alias "$payload")"
[ "$rc" = "2" ] || fail "expected symlink into another company through symlinked root to block, got $rc"

echo "[28] pwd -L root alias is honored when CLAUDE_PROJECT_DIR is unset"
(
  cd "$ROOT_ALIAS"
  logical_root="$(pwd -L)"
  payload="$(jq -cn --arg path "$logical_root/companies/otherco/settings/secret.yaml" --arg cwd "$logical_root" \
    '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:$path}}')"
  rc=0
  : > "$TMP/err.txt"
  printf '%s' "$payload" | env -u CLAUDE_PROJECT_DIR bash "$ROOT_ALIAS/.claude/hooks/mandatory-scope-authorizer.sh" 2>"$TMP/err.txt" || rc=$?
  [ "$rc" = "2" ] || fail "expected cross-company Read from pwd -L root alias to block, got $rc"
)

echo "[29] a parent segment after a symlink is resolved against the symlink target"
install_fixture "indigo"
ln -s "$TMP/companies/otherco/settings" "$TMP/companies/indigo/settings/link"
payload="$(jq -cn --arg path "companies/indigo/settings/link/../secret.yaml" --arg cwd "$TMP" \
  '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:$path}}')"
rc="$(run_hook "$payload")"
[ "$rc" = "2" ] || fail "expected cross-company Read after symlink/.. to block, got $rc"

echo "[30] CLAUDE_PROJECT_DIR fallback accepts a logical HQ root"
install_fixture "indigo"
ROOT_ALIAS="$TMP/logical-root"
ln -s "$TMP" "$ROOT_ALIAS"
cp "$TMP/.claude/hooks/mandatory-scope-authorizer.sh" "$TMP/hook-copy.sh"
cp "$ROOT/.claude/hooks/bash-arith-subst-guard-lib.sh" "$ROOT/.claude/hooks/path-fold-lib.sh" "$TMP/"
payload="$(jq -cn --arg path "$ROOT_ALIAS/companies/otherco/settings/secret.yaml" --arg cwd "$ROOT_ALIAS" \
  '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:$path}}')"
rc=0
printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$ROOT_ALIAS" bash "$TMP/hook-copy.sh" 2>"$TMP/err.txt" || rc=$?
[ "$rc" = "2" ] || fail "expected CLAUDE_PROJECT_DIR root fallback to block cross-company read, got $rc"

echo "[31] pwd -L fallback accepts a logical HQ root"
(
  cd "$ROOT_ALIAS"
  logical_root="$(pwd -L)"
  payload="$(jq -cn --arg path "$logical_root/companies/otherco/settings/secret.yaml" --arg cwd "$logical_root" \
    '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:$path}}')"
  rc=0
  printf '%s' "$payload" | env -u CLAUDE_PROJECT_DIR bash "$TMP/hook-copy.sh" 2>"$TMP/err.txt" || rc=$?
  [ "$rc" = "2" ] || fail "expected pwd -L root fallback to block cross-company read, got $rc"
)

echo "[32] a bind that becomes visible after the initial reads is rechecked"
install_fixture ""
mkdir -p "$TMP/test-bin"
cat > "$TMP/test-bin/sleep" <<EOF
#!/usr/bin/env bash
/bin/sleep "\${1:-0}"
printf 'company_slug: indigo\\n' > "$TMP/workspace/sessions/sess-bound/meta.yaml"
EOF
chmod +x "$TMP/test-bin/sleep"
payload="$(jq -cn --arg cwd "$TMP" \
  '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:($cwd + "/companies/indigo/settings/foo.yaml")}}')"
rc="$(PATH="$TMP/test-bin:$PATH" run_hook "$payload")"
expect_exit 0 "$rc" "delayed bind is rechecked for the same session"
if [ ! -f "$TMP/workspace/sessions/sess-bound/meta.yaml" ]; then
  echo "FAIL: delayed bind became visible" >&2
  REGRESSION_FAILURES=$((REGRESSION_FAILURES + 1))
fi

echo "[33] Bash resolves a statically assigned same-company path variable"
install_fixture "indigo"
command='p=settings/x; cat companies/indigo/$p'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "statically assigned same-company variable is allowed"

echo "[34] Bash resolves each safe value from a bounded company-path loop"
install_fixture "indigo"
command='for p in settings/x settings/y; do cat companies/indigo/$p; done'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "safe company-path loop values are allowed"

echo "[35] Bash blocks a statically resolved other-company variable"
install_fixture "indigo"
command='co=otherco; cat companies/$co/settings/x'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "variable resolving to another company is blocked"

echo "[36] Bash blocks a loop value that traverses out of the bound company"
install_fixture "indigo"
command='for p in settings/x ../../otherco/settings/secret.yaml; do cat companies/indigo/$p; done'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "loop value traversing outside the bound company is blocked"
grep -Fq 'Path: companies/indigo/../../otherco/settings/secret.yaml' "$TMP/err.txt" \
  || fail "traversal denial should report the original path"
grep -Fq 'Reason: expanded path resolves outside companies/indigo' "$TMP/err.txt" \
  || fail "traversal denial should say the path resolves outside the bound company"
if grep -Fq 'Target company: indigo' "$TMP/err.txt"; then
  fail "traversal denial must not label the bound company as the target"
fi

echo "[36a] an unresolved company expansion names the session company"
install_fixture "indigo"
command='cat companies/$unresolved/settings/x'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "unresolved company expansion is blocked"
grep -Fq 'BLOCKED: Unresolvable company-path expansion' "$TMP/err.txt" \
  || fail "unresolved company expansion should use its own header"
grep -Fq 'Path: companies/$unresolved/settings/x' "$TMP/err.txt" \
  || fail "unresolved company expansion should report the literal path"
grep -Fq 'Reason: variable expansion has no statically resolvable value' "$TMP/err.txt" \
  || fail "unresolved company expansion should give its reason"
grep -Fq 'Session company_slug: indigo' "$TMP/err.txt" \
  || fail "unresolved company expansion should name the session company"
if grep -Fq 'Target company: unknown' "$TMP/err.txt"; then
  fail "unresolved company expansion should not report an unknown target company"
fi

echo "[37] Bash ignores a foreign-company path in inert heredoc text"
install_fixture "indigo"
command=$'gh pr create --body "$(cat <<\'BODY\'\ncompanies/otherco/settings/secret.yaml\nBODY\n)"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "foreign-company path in inert heredoc text is ignored"

echo "[38] Bash blocks a heredoc that redirects output into another company"
install_fixture "indigo"
command=$'cat <<\'BODY\' > companies/otherco/settings/generated.yaml\nconfig\nBODY'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "heredoc redirected into another company is blocked"
grep -qi 'Write tool' "$TMP/err.txt" || fail "heredoc company path denial should direct data-file writes to the Write tool"

echo "[39] Bash scans a heredoc executed as a shell script"
install_fixture "indigo"
command=$'bash <<\'SCRIPT\'\ncat companies/otherco/settings/secret.yaml\nSCRIPT'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "foreign path in an executed heredoc remains blocked"

echo "[39a] Bash scans heredoc bodies written to a file the command later executes"
install_fixture "indigo"
for command in \
  $'cat <<\'BODY\' > /tmp/scope-gen.sh\ncat companies/otherco/settings/secret.yaml\nBODY\nbash /tmp/scope-gen.sh' \
  $'cat <<BODY > /tmp/scope-gen.sh\ncat companies/otherco/settings/secret.yaml\nBODY\nbash /tmp/scope-gen.sh' \
  $'cat <<\'BODY\' > /tmp/scope-gen.sh\ncat companies/otherco/settings/secret.yaml\nBODY\n. /tmp/scope-gen.sh' \
  $'cat <<\'BODY\' > scope-gen.sh\ncat companies/otherco/settings/secret.yaml\nBODY\nchmod +x scope-gen.sh && ./scope-gen.sh' \
  $'tee /tmp/scope-gen.py >/dev/null <<\'BODY\'\nopen("companies/otherco/settings/secret.yaml")\nBODY\npython3 /tmp/scope-gen.py'; do
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit 2 "$rc" "executed heredoc file cannot reach another company: ${command##*$'\n'}"
done

echo "[39b] Bash scans here-strings and -c scripts handed to a shell"
install_fixture "indigo"
for command in \
  "bash <<< 'cat companies/otherco/settings/secret.yaml'" \
  "bash -c 'cat companies/otherco/settings/secret.yaml'" \
  "sh -c \"\$(cat <<< 'cat companies/otherco/settings/secret.yaml')\""; do
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit 2 "$rc" "shell input cannot reach another company: $command"
done

echo "[39c] an executed heredoc file inside the bound company is still allowed"
install_fixture "indigo"
command=$'cat <<\'BODY\' > /tmp/scope-gen.sh\ncat companies/indigo/settings/x\nBODY\nbash /tmp/scope-gen.sh'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "executed heredoc file reading the bound company is allowed"

echo "[40] Bash blocks company-root globs that can span tenants"
install_fixture "indigo"
command='for repo in companies/*/knowledge; do printf %s "$repo"; done'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "company-root glob spanning tenants is blocked"

echo "[41] manifest is allowed beside a foreign company path, which remains blocked"
install_fixture "indigo"
command='cat companies/manifest.yaml companies/otherco/settings/x'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "foreign path beside the manifest remains blocked"

echo "[42] Bash ignores a foreign path in a direct GitHub body-file heredoc"
install_fixture "indigo"
command=$'gh pr create --body-file - <<\'BODY\'\ncompanies/otherco/settings/secret.yaml\nBODY'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "foreign-company path in a GitHub body-file heredoc is ignored"

echo "[43] Bash does not treat an echoed assignment as a shell variable value"
install_fixture "indigo"
command='echo "p=settings/x"; cat companies/indigo/$p'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "text that resembles an assignment does not resolve a variable"

echo "[44] Bash blocks a variable that is reassigned to a traversal"
install_fixture "indigo"
command='p=settings/x; p=../../otherco/settings/x; cat companies/indigo/$p'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "reassigned path variable fails closed"

echo "[45] Bash blocks a variable changed by eval before the company path"
install_fixture "indigo"
command="p=settings/x; eval 'p=../../otherco/settings/x'; cat companies/indigo/\$p"
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "variable mutation by eval fails closed"

echo "[46] Bash blocks a loop variable reassigned before the company path"
install_fixture "indigo"
command='for p in settings/x; do p=../../otherco/settings/x; cat companies/indigo/$p; done'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "reassigned loop variable fails closed"

echo "[47] Bash does not ignore a foreign path inside backtick command substitution"
install_fixture "indigo"
command='echo `cat companies/otherco/settings/secret.yaml`'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "backtick command substitution still checks the foreign path"

echo "[48] Bash does not ignore a foreign path inside dollar command substitution"
install_fixture "indigo"
command='printf "$(cat companies/otherco/settings/secret.yaml)"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "dollar command substitution still checks the foreign path"

echo "[49] Bash scans unquoted GitHub body-file heredocs for shell expansion"
install_fixture "indigo"
command=$'gh pr create --body-file - <<BODY\n$(cat companies/otherco/settings/secret.yaml)\nBODY'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "command substitution in an unquoted GitHub body heredoc is blocked"

echo "[50] Bash blocks a foreign path echoed into a pipeline consumer"
install_fixture "indigo"
command='echo companies/otherco/settings/secret.yaml | xargs cat'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "piped echo path is checked against company scope"

echo "[51] Bash resolves repeated path occurrences from their own prefixes"
install_fixture "indigo"
command='p=settings/x; cat companies/indigo/$p; p=../../otherco/settings/secret.yaml; cat companies/indigo/$p'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "later repeated path with mutated variable is blocked"

echo "[52] Bash allows a glob after the literal bound-company prefix"
install_fixture "indigo"
touch "$TMP/companies/indigo/settings/report-a.yaml" "$TMP/companies/indigo/settings/report-b.yaml"
command='cat companies/indigo/settings/report-*.yaml'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "glob after the literal bound-company prefix is allowed"

echo "[52a] Bash 3.2-compatible glob matching tolerates missing globstar"
cat > "$TMP/bash-32-shopt.sh" <<'EOF'
shopt() {
  case " $* " in
    *" globstar "*) return 1 ;;
  esac
  builtin shopt "$@"
}
EOF
command='cat companies/indigo/settings/report-*.yaml'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc=0
printf '%s' "$payload" | BASH_ENV="$TMP/bash-32-shopt.sh" "${BASH_BIN:-bash}" "$TMP/.claude/hooks/mandatory-scope-authorizer.sh" 2>"$TMP/err.txt" || rc=$?
expect_exit 0 "$rc" "contained glob works when globstar is unavailable"

echo "[53] Bash expands a glob in the company segment and checks every tenant it matches"
install_fixture "indigo"
touch "$TMP/companies/indigo/settings/a.yaml" "$TMP/companies/otherco/settings/a.yaml"
command='cat companies/ind*/settings/*.yaml'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "company-segment glob matching only the locked company is allowed"
command='cat companies/*/settings/*.yaml'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "company-segment glob that also matches another tenant is refused"
grep -Fq 'Path: companies/*/settings/*.yaml' "$TMP/err.txt" || fail "company-segment glob block names the glob as written"
if grep -Eq "Path: companies/(otherco|cmp_[A-Z]+)/" "$TMP/err.txt"; then
  fail "company-segment glob block must not name a concrete company path as the operand"
fi
grep -Fq 'Reason: the glob spans company folders' "$TMP/err.txt" || fail "company-segment glob block gives the glob reason"
if grep -Fq 'Target company:' "$TMP/err.txt"; then
  fail "company-segment glob block must not name a target company"
fi
# Regression (feedback 22679f15): a glob over a project name that exists under
# no other company must still be reported as the glob.
command='ls companies/*/projects/no-such-project-22679f15'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "glob over companies/*/projects/<name> stays blocked"
grep -Fq 'Path: companies/*/projects/no-such-project-22679f15' "$TMP/err.txt" || fail "project glob block names the operand as written"
if grep -Eq "Path: companies/(otherco|cmp_[A-Z]+)/" "$TMP/err.txt"; then
  fail "project glob block must not name a concrete company path"
fi
command='cat companies/[io]therco/settings/*.yaml'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "character class selecting another company is refused"

echo "[54] Bash refuses a glob under another company"
install_fixture "indigo"
command='cat companies/otherco/settings/*.yaml'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "glob under another company is refused"
grep -Fq "the literal prefix before the glob does not resolve inside companies/indigo" "$TMP/err.txt" || fail "other-company glob is refused by its out-of-scope prefix"

echo "[55] Bash refuses a glob that escapes the bound company with parent segments"
install_fixture "indigo"
command='cat companies/indigo/settings/../../otherco/settings/*.yaml'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "parent traversal glob escape is refused"
grep -Fq "the literal prefix before the glob does not resolve inside companies/indigo" "$TMP/err.txt" || fail "parent traversal glob is refused by its normalized prefix"

echo "[56] Bash refuses a glob through a symlink into another company"
install_fixture "indigo"
ln -s "$TMP/companies/otherco/settings" "$TMP/companies/indigo/settings/foreign-link"
touch "$TMP/companies/otherco/settings/escape.yaml"
command='cat companies/indigo/settings/foreign-link/*.yaml'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "symlink glob escape is refused"
grep -Fq "the literal prefix before the glob does not resolve inside companies/indigo" "$TMP/err.txt" || fail "symlink glob is refused by its resolved out-of-scope prefix"

echo "[57] Bash refuses brace expansion that reaches another company"
install_fixture "indigo"
command='cat companies/{indigo,otherco}/settings/.keep'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "brace expansion reaching another company is refused"
grep -Fq "Path: companies/otherco/settings/.keep" "$TMP/err.txt" || fail "brace block names the expanded foreign path"

echo "[58] Bash refuses a glob when no company is bound"
install_fixture ""
command='cat companies/indigo/settings/*.yaml'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "unbound session glob is refused"

echo "[59] Bash refuses a glob match that escapes after a literal bound-company prefix"
install_fixture "indigo"
touch "$TMP/companies/otherco/settings/leak.yaml"
command='cat companies/indigo/set*/../../otherco/settings/*.yaml'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "per-match realpath escape after glob is refused"
grep -Fq "a glob match resolves outside companies/indigo" "$TMP/err.txt" || fail "post-glob traversal is refused by per-match realpath check"

echo "[60] Bash allows an absolute glob below the bound-company prefix"
install_fixture "indigo"
touch "$TMP/companies/indigo/settings/report-absolute.yaml"
command="cat $TMP/companies/indigo/settings/report-*.yaml"
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "absolute bound-company glob is allowed"

echo "[61] Bash refuses an absolute glob below another company"
install_fixture "indigo"
touch "$TMP/companies/otherco/settings/report-absolute.yaml"
command="cat $TMP/companies/otherco/settings/report-*.yaml"
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "absolute other-company glob is refused"
grep -Fq "the literal prefix before the glob does not resolve inside companies/indigo" "$TMP/err.txt" || fail "absolute other-company glob is refused by its out-of-scope prefix"

echo "[62] Bash expands a plain brace under the bound company and checks each word"
install_fixture "indigo"
for probe_case in \
  'mkdir -p companies/indigo/settings/{a,b}:0' \
  'ls companies/indigo/{settings,settings/x}:0' \
  'cat companies/indigo/{settings,../otherco/settings}/.keep:2' \
  'cat companies/indigo/{settings,"../otherco/settings"}/.keep:2' \
  'co=otherco; cat companies/indigo/{settings,../$co/settings}/.keep:2' \
  'cat companies/indigo/{a,{b,../../otherco}}/settings/.keep:2'; do
  probe_command="${probe_case%:*}"
  probe_expect="${probe_case##*:}"
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$probe_command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit "$probe_expect" "$rc" "bound-company brace: $probe_command"
done

echo "[63] same-session Task subagents use distinct bindings and never fall back"
install_fixture "indigo"
. "$ROOT/core/scripts/lib/session-scope-capability.sh"
session_scope_mint "$TMP" "sess-bound" "indigo" "agent-A"
session_scope_mint "$TMP" "sess-bound" "otherco" "agent-B"
caller_payload() {
  local aid="$1" atype="$2" company="$3" sid="${4:-sess-bound}"
  jq -cn --arg cwd "$TMP" --arg aid "$aid" --arg atype "$atype" --arg company "$company" --arg sid "$sid" \
    '{tool_name:"Write",session_id:$sid,cwd:$cwd,
      agent_id:$aid,agent_type:$atype,
      tool_input:{file_path:($cwd + "/companies/" + $company + "/settings/foo.yaml")}}'
}
rc="$(run_hook "$(caller_payload agent-A general-purpose indigo)")"
expect_exit 0 "$rc" "agent A writes within A"
rc="$(run_hook "$(caller_payload agent-A general-purpose otherco)")"
expect_exit 2 "$rc" "agent A cannot write within B"
rc="$(run_hook "$(caller_payload agent-B general-purpose otherco)")"
expect_exit 0 "$rc" "agent B writes within B"
rc="$(run_hook "$(caller_payload agent-B general-purpose indigo)")"
expect_exit 2 "$rc" "agent B cannot write within A"

echo "[64] unbound and malformed subagent identities fail closed"
mkdir -p "$TMP/workspace/sessions/sess-nocap"
rc="$(run_hook "$(caller_payload agent-unbound general-purpose indigo sess-nocap)")"
expect_exit 2 "$rc" "unbound subagent tuple with no parent capability is denied"
grep -qi 'restart or respawn the subagent' "$TMP/err.txt" || fail "valid but unbound subagent denial tells the caller to restart or respawn"
rc="$(run_hook "$(caller_payload '../agent-A' general-purpose indigo)")"
expect_exit 2 "$rc" "malformed agent_id is denied"
payload="$(jq -cn --arg cwd "$TMP" \
  '{tool_name:"Write",session_id:"sess-bound",cwd:$cwd,agent_id:7,agent_type:"general-purpose",
    tool_input:{file_path:($cwd + "/companies/indigo/settings/foo.yaml")}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "non-string agent_id is denied"
grep -qi 'invalid agent_id' "$TMP/err.txt" || fail "non-string agent_id is not coerced into a caller identity"
rc="$(run_hook "$(caller_payload agent-A '' indigo '../sess-bound')")"
expect_exit 2 "$rc" "malformed session_id is denied"
grep -qi 'invalid session_id' "$TMP/err.txt" || fail "malformed session denial identifies the invalid caller identity"
rc="$(run_hook "$(caller_payload '' general-purpose indigo)")"
expect_exit 2 "$rc" "agent_type without agent_id is denied"
grep -qi 'restart the session' "$TMP/err.txt" || fail "missing-id subagent denial tells the caller to restart"
rc="$(run_hook "$(caller_payload agent-A '' indigo)")"
expect_exit 0 "$rc" "valid agent_id selects tuple even when agent_type is absent"

echo "[65] main thread keeps its legacy session binding"
rc="$(run_hook "$(caller_payload '' '' indigo)")"
expect_exit 0 "$rc" "main thread without agent identity uses session binding"

echo "[65a] an invalid agent_id denial says where the id came from and describes it without printing it"
# "This call has an invalid agent_id" alone gives no way to tell which value was
# refused, or whether it came from the hook payload or from HQ_HOOK_AGENT_ID.
install_fixture "indigo"
run_hook_env() {
  # run_hook_env <payload> [NAME=value ...]: the hook with extra environment.
  local payload="$1" rc=0
  shift
  : > "$TMP/err.txt"
  printf '%s' "$payload" | env "$@" "${BASH_BIN:-bash}" "$TMP/.claude/hooks/mandatory-scope-authorizer.sh" 2>"$TMP/err.txt" || rc=$?
  printf '%s' "$rc"
}
main_payload_65a="$(caller_payload '' '' indigo | jq -c 'del(.agent_id, .agent_type)')"
rc="$(run_hook "$(caller_payload '../agent-A' general-purpose indigo)")"
expect_exit 2 "$rc" "payload agent_id with a slash is denied"
grep -Fq 'This call has an invalid agent_id' "$TMP/err.txt" || fail "the invalid agent_id sentence is kept"
grep -Fq 'agent_id source: hook payload' "$TMP/err.txt" || fail "payload-sourced denial names the payload: $(cat "$TMP/err.txt")"
grep -Fq 'agent_id value: 10 bytes' "$TMP/err.txt" || fail "denial gives the byte length: $(cat "$TMP/err.txt")"
grep -Fq "'/' (0x2F)" "$TMP/err.txt" || fail "denial lists the rejected slash: $(cat "$TMP/err.txt")"
if grep -Fq '../agent-A' "$TMP/err.txt"; then fail "denial must not print the raw agent_id"; fi

rc="$(run_hook_env "$main_payload_65a" HQ_HOOK_AGENT_ID='x y' HQ_HOOK_AGENT_TYPE='')"
expect_exit 2 "$rc" "malformed HQ_HOOK_AGENT_ID still fails closed"
grep -Fq 'agent_id source: environment variable HQ_HOOK_AGENT_ID' "$TMP/err.txt" || fail "environment-sourced denial names the variable: $(cat "$TMP/err.txt")"
grep -Fq 'agent_id value: 3 bytes' "$TMP/err.txt" || fail "environment denial gives the byte length: $(cat "$TMP/err.txt")"
grep -Fq 'space (0x20)' "$TMP/err.txt" || fail "environment denial lists the rejected space: $(cat "$TMP/err.txt")"
grep -Fq 'agent_id in the hook payload: absent' "$TMP/err.txt" || fail "environment denial reports that the payload names no agent: $(cat "$TMP/err.txt")"
grep -Fq 'already set in the environment of the process that ran this hook' "$TMP/err.txt" || fail "environment denial states where the refused value was set: $(cat "$TMP/err.txt")"
# The model reads this text. It states the source and must not tell the reader
# to restart a process, which a session should not do on its own.
if grep -Eqi 'restart the (process|hq daemon|daemon)' "$TMP/err.txt"; then fail "environment denial must not instruct a process or daemon restart: $(cat "$TMP/err.txt")"; fi

rc="$(run_hook_env "$main_payload_65a" HQ_HOOK_AGENT_ID='x y')"
expect_exit 2 "$rc" "HQ_HOOK_AGENT_ID without HQ_HOOK_AGENT_TYPE still fails closed"
grep -Fq 'agent_id source: environment variable HQ_HOOK_AGENT_ID' "$TMP/err.txt" || fail "lone HQ_HOOK_AGENT_ID is named as the source: $(cat "$TMP/err.txt")"

rc="$(run_hook_env "$(caller_payload agent-A general-purpose indigo)" HQ_HOOK_AGENT_ID='x y' HQ_HOOK_AGENT_TYPE='')"
expect_exit 2 "$rc" "malformed HQ_HOOK_AGENT_ID is not replaced by a valid payload agent_id"
grep -Fq 'agent_id in the hook payload: a string of 7 characters' "$TMP/err.txt" || fail "environment denial describes the payload agent_id: $(cat "$TMP/err.txt")"

rc="$(run_hook_env "$main_payload_65a" HQ_HOOK_AGENT_ID="$(printf 'a\001b\033[31mc')" HQ_HOOK_AGENT_TYPE='')"
expect_exit 2 "$rc" "HQ_HOOK_AGENT_ID with control bytes is denied"
if LC_ALL=C grep -q "$(printf '[\001\033]')" "$TMP/err.txt"; then fail "denial must not print raw control bytes"; fi
grep -Fq '0x01' "$TMP/err.txt" || fail "denial lists the 0x01 byte: $(cat "$TMP/err.txt")"
grep -Fq '0x1B' "$TMP/err.txt" || fail "denial lists the escape byte: $(cat "$TMP/err.txt")"
grep -Fq "'[' (0x5B)" "$TMP/err.txt" || fail "denial lists the printable bracket: $(cat "$TMP/err.txt")"

long_agent_id="$(printf '%s' ' !#$%&()*+,/:;<=>?@[]^{|}~'; printf 'a%.0s' $(seq 1 5000))"
rc="$(run_hook_env "$main_payload_65a" HQ_HOOK_AGENT_ID="$long_agent_id" HQ_HOOK_AGENT_TYPE='')"
expect_exit 2 "$rc" "very long HQ_HOOK_AGENT_ID is denied"
grep -Fq 'agent_id value: 5026 bytes' "$TMP/err.txt" || fail "denial gives the full length of a long value: $(cat "$TMP/err.txt")"
grep -Fq 'and 14 more' "$TMP/err.txt" || fail "denial caps the rejected-character list: $(cat "$TMP/err.txt")"
value_line_bytes="$(grep -F 'agent_id value:' "$TMP/err.txt" | LC_ALL=C wc -c | tr -d ' ')"
[ "$value_line_bytes" -le 400 ] || fail "the agent_id value line is capped (got $value_line_bytes bytes)"

rc="$(run_hook_env "$main_payload_65a" HQ_HOOK_AGENT_ID='..' HQ_HOOK_AGENT_TYPE='')"
expect_exit 2 "$rc" "HQ_HOOK_AGENT_ID of .. is denied"
grep -Fq "is '.' or '..'" "$TMP/err.txt" || fail "a dot-only agent_id is explained: $(cat "$TMP/err.txt")"

payload="$(jq -cn --arg cwd "$TMP" \
  '{tool_name:"Write",session_id:"sess-bound",cwd:$cwd,agent_id:7,agent_type:"general-purpose",
    tool_input:{file_path:($cwd + "/companies/indigo/settings/foo.yaml")}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "non-string agent_id is still denied"
grep -Fq 'agent_id source: hook payload' "$TMP/err.txt" || fail "non-string denial names the payload: $(cat "$TMP/err.txt")"
grep -Fq 'agent_id value: not a JSON string (number)' "$TMP/err.txt" || fail "non-string denial names the JSON type: $(cat "$TMP/err.txt")"

payload="$(jq -cn --arg cwd "$TMP" \
  '{tool_name:"Write",session_id:"sess-bound",cwd:$cwd,agent_id:"agent\u0000A",agent_type:"general-purpose",
    tool_input:{file_path:($cwd + "/companies/indigo/settings/foo.yaml")}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "agent_id with an embedded NUL is denied, not truncated to a valid id"
grep -Fq 'This call has an invalid agent_id' "$TMP/err.txt" || fail "embedded-NUL agent_id is reported as invalid: $(cat "$TMP/err.txt")"
grep -Fq 'contains a NUL character' "$TMP/err.txt" || fail "embedded-NUL denial says so: $(cat "$TMP/err.txt")"

echo "[65b] an empty or absent agent_id is the main thread on a jq that reads a NUL pattern as empty"
# Defensive case. A jq that handed the regex or separator "\u0000" to a
# C-string API would read it as the empty pattern. gsub("\u0000"; marker) would
# then rewrite an EMPTY agent_id into the marker and every main-thread call
# would look like a subagent with an invalid id. No jq build is known to do
# that (1.6, 1.7.1 and 1.8.2 handle the pattern correctly), so the shim below
# is the real jq with that defect simulated.
install_fixture "indigo"
session_scope_mint "$TMP" "sess-bound" "indigo" "agent-A"
real_jq="$(type -P jq)"
mkdir -p "$TMP/nul-jq"
{
  printf '#!/usr/bin/env bash\n'
  printf 'args=()\n'
  printf 'for arg in "$@"; do\n'
  printf '  arg="${arg//gsub(\\"\\\\u0000\\"/gsub(\\"\\"}"\n'
  printf '  arg="${arg//split(\\"\\\\u0000\\"/split(\\"\\"}"\n'
  printf '  args+=("$arg")\n'
  printf 'done\n'
  printf 'exec %q "${args[@]}"\n' "$real_jq"
} > "$TMP/nul-jq/jq"
chmod +x "$TMP/nul-jq/jq"
shim_probe="$(printf '{}' | "$TMP/nul-jq/jq" -j '"" | gsub("\u0000"; "MARK")')"
[ "$shim_probe" = "MARK" ] || fail "the NUL-pattern jq shim must reproduce the defect (got '$shim_probe')"
rc="$(run_hook_env "$main_payload_65a" PATH="$TMP/nul-jq:$PATH")"
expect_exit 0 "$rc" "absent agent_id stays the main thread on a NUL-pattern jq"
rc="$(run_hook_env "$(caller_payload '' '' indigo)" PATH="$TMP/nul-jq:$PATH")"
expect_exit 0 "$rc" "empty agent_id stays the main thread on a NUL-pattern jq"
rc="$(run_hook_env "$(caller_payload agent-A general-purpose indigo)" PATH="$TMP/nul-jq:$PATH")"
expect_exit 0 "$rc" "a valid agent_id is not rewritten on a NUL-pattern jq"
rc="$(run_hook_env "$(caller_payload '../agent-A' general-purpose indigo)" PATH="$TMP/nul-jq:$PATH")"
expect_exit 2 "$rc" "a malformed agent_id still fails closed on a NUL-pattern jq"
rc="$(run_hook_env "$(caller_payload '' general-purpose indigo)" PATH="$TMP/nul-jq:$PATH")"
expect_exit 2 "$rc" "agent_type without agent_id still fails closed on a NUL-pattern jq"
if grep -Eq 'gsub\("\\u0000"|split\("\\u0000"' "$ROOT/.claude/hooks/mandatory-scope-authorizer.sh"; then
  fail "the scope authorizer must not match on a NUL pattern (gsub or split on \\u0000)"
fi

echo "[66] Task subagent inherits its parent's capability on first use"
# Claude Code fires no SessionStart for a Task subagent (feedback_284bc210), so
# the child tuple is pinned from the parent's main-thread capability.
FX_SUBAGENT="$ROOT/core/scripts/tests/fixtures/scope-authorizer/pretooluse-task-subagent.json"
FX_SID="$(jq -r '.session_id' "$FX_SUBAGENT")"
FX_AID="$(jq -r '.agent_id' "$FX_SUBAGENT")"
FX_TUPLE="$TMP/workspace/sessions/$FX_SID/agents/$FX_AID/scope-capability.json"
fixture_payload() {
  local company="$1"
  sed -e "s#__HQ_ROOT__#$TMP#g" -e "s#__COMPANY__#$company#g" "$FX_SUBAGENT" | jq -c .
}
install_fixture ""
. "$ROOT/core/scripts/lib/session-scope-capability.sh"
mkdir -p "$TMP/workspace/sessions/$FX_SID"
session_scope_mint "$TMP" "$FX_SID" "indigo"
[ ! -e "$FX_TUPLE" ] || fail "fixture tuple must not exist before the first call"
rc="$(run_hook "$(fixture_payload indigo)")"
expect_exit 0 "$rc" "new subagent reads its parent's company"
[ "$(jq -r '.company_slug' "$FX_TUPLE" 2>/dev/null)" = "indigo" ] || fail "child tuple should record the parent's company"
[ "$(jq -r '.agent_id' "$FX_TUPLE" 2>/dev/null)" = "$FX_AID" ] || fail "child tuple should name the subagent"
rc="$(run_hook "$(fixture_payload otherco)")"
expect_exit 2 "$rc" "new subagent cannot read outside its parent's company"
[ "$(jq -r '.company_slug' "$FX_TUPLE")" = "indigo" ] || fail "denied call must not change the child tuple"

echo "[66a] meta.yaml without a parent capability never binds a subagent"
install_fixture ""
mkdir -p "$TMP/workspace/sessions/$FX_SID"
printf 'company_slug: indigo\n' > "$TMP/workspace/sessions/$FX_SID/meta.yaml"
rc="$(run_hook "$(fixture_payload indigo)")"
expect_exit 2 "$rc" "subagent with only parent meta.yaml is denied"
grep -qi 'restart or respawn the subagent' "$TMP/err.txt" || fail "unbound subagent denial tells the caller to respawn"
[ ! -e "$FX_TUPLE" ] || fail "no child tuple may be minted from meta.yaml"

echo "[66b] parent rebind after the child's first call does not move the child"
install_fixture ""
mkdir -p "$TMP/workspace/sessions/$FX_SID"
session_scope_mint "$TMP" "$FX_SID" "indigo"
rc="$(run_hook "$(fixture_payload indigo)")"
expect_exit 0 "$rc" "child first call pins the parent's company"
session_scope_mint_set "$TMP" "$FX_SID" "otherco"
rc="$(run_hook "$(fixture_payload otherco)")"
expect_exit 2 "$rc" "child cannot follow the parent's rebind"
rc="$(run_hook "$(fixture_payload indigo)")"
expect_exit 0 "$rc" "child keeps its original company"
[ "$(jq -r '.company_slug' "$FX_TUPLE")" = "indigo" ] || fail "child tuple must not be rewritten after a parent rebind"
main_payload="$(fixture_payload otherco | jq -c 'del(.agent_id, .agent_type)')"
rc="$(run_hook "$main_payload")"
expect_exit 0 "$rc" "parent main thread uses its new binding"

echo "[66c] an existing malformed child tuple is never overwritten"
install_fixture ""
mkdir -p "$TMP/workspace/sessions/$FX_SID/agents/$FX_AID"
session_scope_mint "$TMP" "$FX_SID" "indigo"
printf '{"session_id":"%s","agent_id":"%s","company_slug":"../x"}\n' "$FX_SID" "$FX_AID" > "$FX_TUPLE"
rc="$(run_hook "$(fixture_payload indigo)")"
expect_exit 2 "$rc" "malformed child tuple fails closed"
[ "$(jq -r '.company_slug' "$FX_TUPLE")" = "../x" ] || fail "malformed child tuple must not be replaced by inheritance"

echo "[66d] legacy session-only capability still authorizes the main thread"
install_fixture ""
mkdir -p "$TMP/workspace/sessions/legacy-sid"
jq -n '{session_id:"legacy-sid",company_slug:"indigo",minted_at:"2026-10-05T00:00:00Z"}' \
  > "$TMP/workspace/sessions/legacy-sid/scope-capability.json"
payload="$(jq -cn --arg cwd "$TMP" \
  '{tool_name:"Write",session_id:"legacy-sid",cwd:$cwd,tool_input:{file_path:($cwd + "/companies/indigo/settings/foo.yaml")}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "legacy capability still authorizes main thread"

echo "[67] quoted cat heredoc body is data written to an allowed workspace target"
install_fixture "indigo"
mkdir -p "$TMP/workspace/hq-core"
command=$'cat > workspace/hq-core/note.md <<\'EOF\'\nsee companies/indigo/projects/$p/prd.json\nEOF'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "quoted heredoc body mentioning a company path is literal data"

echo "[68] unquoted cat heredoc body allows plain variable text at an allowed target"
install_fixture "indigo"
mkdir -p "$TMP/workspace/hq-core"
command=$'cat > workspace/hq-core/note.md <<EOF\nsee companies/indigo/projects/$p/prd.json\nEOF'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "unquoted heredoc plain variable text is not a filesystem operand"

echo "[68a] tee heredoc body is data written to an allowed workspace target"
install_fixture "indigo"
mkdir -p "$TMP/workspace/hq-core"
command=$'tee > workspace/hq-core/note.md <<EOF\nsee companies/indigo/projects/$p/prd.json\nEOF'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "tee redirect keeps unquoted heredoc plain text out of path checks"

echo "[69] unresolved list-derived company paths stay blocked"
install_fixture "indigo"
command='for p in $(ls companies/*/projects); do cat companies/$p/prd.json; done'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "command-substitution loop with unresolved company path is refused"

echo "[70] heredoc redirect to another company stays blocked"
install_fixture "indigo"
command=$'cat > companies/otherco/settings/note.md <<EOF\nplain data\nEOF'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "heredoc output redirect to another company is refused"

echo "[71] heredoc fed to bash remains fully scanned"
install_fixture "indigo"
command=$'bash <<EOF\ncat companies/otherco/settings/secret.yaml\nEOF'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "interpreter heredoc body is fully scanned"

echo "[72] command substitution in an unquoted data heredoc remains checked"
install_fixture "indigo"
mkdir -p "$TMP/workspace/hq-core"
command=$'cat > workspace/hq-core/note.md <<EOF\n$(cat companies/otherco/settings/secret.yaml)\nEOF'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "unquoted heredoc command substitution is scanned"

# Expected exit 2: the path is unresolvable when the hook checks it, so the guard fails closed (IC-0019, #1135).
echo "[73] unresolved workspace positional path is denied without confinement proof"
install_fixture "indigo"
command='function read_brief() { cat companies/indigo/settings/.keep; cat --brief-file workspace/lane-briefs/hq-core/$2; }; read_brief --company indigo note.md'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
if [ "$rc" != "0" ]; then cat "$TMP/err.txt" >&2; fi
expect_exit 2 "$rc" "workspace positional expansion fails closed"

echo "[74] unresolved companies positional operand stays blocked with workspace path"
install_fixture "indigo"
command='function read_brief() { cat companies/$1/settings/.keep; cat --brief-file workspace/lane-briefs/hq-core/$2; }; read_brief otherco note.md'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "unresolved companies positional operand remains blocked"

echo "[75] quoted text option keeps a company-looking string out of path checks"
install_fixture "indigo"
command='hq dm send --text "See companies/indigo/projects/$p/prd.json and core/scripts/resumework.sh"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "quoted --text content is data, not a path operand"

echo "[75b] quoted positional hq dm message is data, not a path operand"
for command in \
  'hq dm send alice@example.com "Budget is $5,000, see companies/otherco/projects/x/prd.json"' \
  "hq dm send alice@example.com 'Budget is \$5,000 see companies/otherco/projects/x/prd.json'" \
  'hq dm alice@example.com "see companies/otherco/projects/x/prd.json"' \
  'hq dm send alice@example.com "see companies/otherco/projects/x/prd.json" --audience human'; do
  install_fixture "indigo"
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit 0 "$rc" "quoted positional dm message allowed: $command"
done
for command in \
  'hq dm send alice@example.com "ok"; cat companies/otherco/settings/.keep' \
  'hq dm send alice@example.com "ok" && cat companies/otherco/settings/.keep'; do
  install_fixture "indigo"
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit 2 "$rc" "path read chained after dm still blocked: $command"
done

echo "[76] same quoted company string is blocked when cat opens it"
install_fixture "indigo"
command='cat "companies/indigo/projects/$p/prd.json"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "quoted company path opened by cat remains blocked"

echo "[77] workspace heredoc prose names company and script paths with variable text"
install_fixture "indigo"
mkdir -p "$TMP/workspace/hq-core"
command=$'cat > workspace/hq-core/note.md <<EOF\nReview companies/indigo/projects/$p/prd.json and core/scripts/resumework.sh before shipping.\nEOF'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "heredoc prose paths and plain variable text remain data"

echo "[78] heredoc's same company path is blocked when cat opens it"
install_fixture "indigo"
command='cat "companies/indigo/projects/$p/prd.json"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "company path named in prose is blocked as a real cat operand"

# Expected exit 2: the path is unresolvable when the hook checks it, so the guard fails closed (IC-0019, #1135).
echo "[79] unknown positional and loop values under workspace fail closed"
install_fixture "indigo"
command='function write_brief() { hq docs create --text-file workspace/lane-briefs/hq-core/$2; for p in one two; do printf "%s\\n" "workspace/lane-briefs/hq-core/$p"; done; }; write_brief --company indigo brief.md'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
if [ "$rc" != "0" ]; then cat "$TMP/err.txt" >&2; fi
expect_exit 2 "$rc" "text-file workspace path with unresolved values fails closed"

# Expected exit 2: the path is unresolvable when the hook checks it, so the guard fails closed (IC-0019, #1135).
echo "[80] function positional workspace path fails closed beside a literal company path"
install_fixture "indigo"
command='mk(){ cat companies/indigo/projects/a/p; cat --brief-file workspace/lane-briefs/hq-core/$2; }; mk a b.md; mk c c.md'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
if [ "$rc" != "0" ]; then cat "$TMP/err.txt" >&2; fi
expect_exit 2 "$rc" "function positional workspace path lacks confinement proof"

echo "[81] function positional traversal into another company stays blocked"
install_fixture "indigo"
command='mk(){ cat --brief-file workspace/lane-briefs/hq-core/$2; }; mk a ../../companies/otherco/s'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "function positional traversal into another company is blocked"

echo "[82] unresolved workspace positional operand is denied without confinement proof"
install_fixture "indigo"
command='cat workspace/$1'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "unresolved workspace positional operand fails closed"
grep -Fq 'Path: workspace/$1' "$TMP/err.txt" || fail "unresolved workspace positional denial should print the literal operand"

# Expected exit 2: the path is unresolvable when the hook checks it, so the guard fails closed (IC-0019, #1135).
echo "[83] workspace loop values fail closed without confinement proof"
install_fixture "indigo"
command='for l in A B; do ls workspace/lanes-runs/${l}_x/; done'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "workspace loop values are not proven confined"

echo "[84] hq runners message body is inert message text"
install_fixture "indigo"
command='hq runners message lane-1 --text "Review companies/otherco/s"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "hq runners message text is not a file operand"

echo "[84b] the deprecated hq lanes alias keeps message text inert"
install_fixture "indigo"
command='hq lanes message lane-1 --text "Review companies/otherco/s"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "hq lanes message text is not a file operand"

# US-035 parity: the runners spelling must never let through anything the
# lanes spelling blocks, and the reverse. Each command runs in both spellings;
# both must give the expected exit, so a widening on either side fails here.
echo "[84c] hq runners and hq lanes get the same scope decision"
scope_parity_case() {
  local expect="$1" tail="$2" group rc
  for group in runners lanes; do
    install_fixture "indigo"
    command="hq $group $tail"
    payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
      '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
    rc="$(run_hook "$payload")"
    expect_exit "$expect" "$rc" "parity ($group): hq $group $tail"
  done
}
scope_parity_case 0 'message lane-1 --text "Review companies/otherco/s"'
scope_parity_case 0 'link report --state working --text "Review companies/otherco/s"'
scope_parity_case 0 'message lane-1 --text "Read companies/indigo/settings/x"'
scope_parity_case 2 'message lane-1 --brief-file companies/otherco/settings/x'
scope_parity_case 2 'create --brief-file companies/otherco/settings/x'
scope_parity_case 2 'stop companies/otherco/settings/x'
scope_parity_case 2 'message lane-1 --text "x" > companies/otherco/settings/x'
scope_parity_case 2 'message lane-1 --text "x"; cat companies/otherco/settings/x'
scope_parity_case 2 'message lane-1 --text "$(cat companies/otherco/settings/x)"'
scope_parity_case 2 'link report --text-file companies/otherco/settings/x'
# A look-alike group name gets no message contract from either spelling.
for look_alike in runnersx lanesx; do
  install_fixture "indigo"
  command="hq $look_alike message lane-1 --text \"Review companies/otherco/s\""
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit 2 "$rc" "parity: hq $look_alike message text is checked as a path"
done

echo "[85] gh pr comment body is inert message text"
install_fixture "indigo"
command='gh pr comment 1132 --body "Review companies/otherco/s"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "gh pr comment body is not a file operand"

echo "[86] python body text that names a company remains blocked"
install_fixture "indigo"
command='python3 tool.py --body "companies/otherco/s"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "python body value is not covered by the text-only command exemption"

echo "[87] unresolved workspace path is denied beside a company operand"
install_fixture "indigo"
command='cat companies/indigo/projects/a/p; cat workspace/x/$2'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "unknown workspace positional operand fails closed beside a company path"
grep -Fq 'Path: workspace/x/$2' "$TMP/err.txt" || fail "workspace positional denial beside a company path should print the literal operand"

echo "[88] unresolved personal path is denied without confinement proof"
install_fixture "indigo"
command='cat personal/$x'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "unknown personal operand fails closed"
grep -Fq 'Path: personal/$x' "$TMP/err.txt" || fail "personal positional denial should print the literal operand"

echo "[89] unresolved function positional path under workspace fails closed"
install_fixture "indigo"
command='mk(){ cat --brief-file workspace/lane-briefs/hq-core/$2; }; mk a good.md; mk a "$target"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "unknown workspace function argument fails closed"

echo "[90] workspace variable assigned literally in the command resolves"
install_fixture "indigo"
command='brief=b.md; cat workspace/lane-briefs/hq-core/$brief'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "literal workspace assignment resolves"

echo "[91] git -C resolves pwd forms against the command cwd"
install_fixture "indigo"
mkdir -p "$TMP/companies/indigo/projects/a" "$TMP/companies/otherco"
for command in \
  'git -C "$(pwd)/companies/indigo/projects/a" status' \
  'git -C "$PWD/companies/indigo/projects/a" status' \
  'git -C "$(pwd -P)/companies/indigo/projects/a" status'; do
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  if [ "$rc" != "0" ]; then cat "$TMP/err.txt" >&2; fi
  expect_exit 0 "$rc" "git -C resolves a safe pwd form to the bound company"
done

echo "[92] git -C pwd form still blocks another company"
install_fixture "indigo"
mkdir -p "$TMP/companies/otherco"
command='git -C "$(pwd)/companies/otherco" status'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "git -C pwd expansion to another company remains blocked"

echo "[93] enabled ordered lock permits A and B while C and malformed sets fail closed"
install_fixture "indigo"
mkdir -p "$TMP/flagbin"
cat >"$TMP/flagbin/node" <<'NODE'
#!/bin/sh
printf 'true\n'
NODE
chmod +x "$TMP/flagbin/node"
. "$ROOT/core/scripts/lib/session-scope-capability.sh"
session_scope_mint_set "$TMP" sess-bound indigo,otherco
ORIGINAL_PATH="$PATH"
export PATH="$TMP/flagbin:$PATH"
for co in indigo otherco; do
  payload="$(jq -cn --arg cwd "$TMP" --arg co "$co" \
    '{tool_name:"Write",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:($cwd + "/companies/" + $co + "/settings/new.yaml")}}')"
  rc="$(run_hook "$payload")"
  expect_exit 0 "$rc" "locked session writes within $co"
done
payload="$(jq -cn --arg cwd "$TMP" '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:($cwd + "/companies/cmp_FIXTURE/settings/x")}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "locked A+B session still blocks C"
mkdir -p "$TMP/workspace/sessions/sess-unbound"
payload="$(jq -cn --arg cwd "$TMP" '{tool_name:"Read",session_id:"sess-unbound",cwd:$cwd,tool_input:{file_path:($cwd + "/companies/indigo/settings/x")}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "multi-company flag does not bind an unbound session"
jq '.company_slugs = ["indigo", 3]' "$TMP/workspace/sessions/sess-bound/scope-capability.json" >"$TMP/malformed-cap.json"
cp "$TMP/malformed-cap.json" "$TMP/workspace/sessions/sess-bound/scope-capability.json"
payload="$(jq -cn --arg cwd "$TMP" '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:($cwd + "/companies/indigo/settings/x")}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "malformed company_slugs capability fails closed"
payload="$(jq -cn --arg cwd "$TMP" '{tool_name:"Read",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:($cwd + "/companies/indigo")}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "malformed company_slugs capability blocks primary company root"
cat >"$TMP/flagbin/node" <<'NODE'
#!/bin/sh
printf 'false\n'
NODE
chmod +x "$TMP/flagbin/node"
session_scope_mint_set "$TMP" sess-bound indigo,otherco
rm -f "$HOME/.hq/hook-flag.multi-company-session-lock.indigo"
payload="$(jq -cn --arg cwd "$TMP" '{tool_name:"Write",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:($cwd + "/companies/otherco/settings/blocked.yaml")}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "explicit multi-company false keeps authorizer on primary only"
export PATH="$ORIGINAL_PATH"

# [94]-[107] cover feedback_2e99a50c-5f75-41e3-8c04-f879ee923973: the guard
# refused Bash commands that touch no company at all, and told the agent to bind
# a company to get past them. Every allow case below is paired with the company
# case it must keep refusing.
#
# Two of the reported refusals are CORRECT and stay: an interpreter heredoc body
# ([99]) and a command substitution ([102], [103]) can both reach a tenant path
# in ways no static check can bound, so they fail closed. Those cases are here
# as attacks that must keep being refused, not as false positives.
#
# OUTSIDE is deliberately not under $TMP (the fixture's HQ_ROOT). It need not
# exist: the property under test is that a path resolving outside the HQ root
# has no tenant to authorize against.
OUTSIDE="/tmp/hq-scope-outside-$$"

echo "[94] absolute out-of-HQ path held in a shell variable is out of scope"
install_fixture ""
command="D=$OUTSIDE/plugin-authoring; grep -n -i \"skill\" \$D/types/claude-code.d.ts"
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "variable holding an absolute path outside HQ is not a company path"

echo "[95] out-of-HQ write target held in a shell variable is out of scope"
install_fixture ""
command="M=$OUTSIDE/dev-mods/sess/story-progress; mkdir -p \$M/.claude-plugin \$M/hooks"
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "mkdir under an out-of-HQ variable path is not a company write"

echo "[96] variable holding an absolute company path still fails closed"
install_fixture "indigo"
command="C=$TMP/companies/otherco; cat \$C/settings/x"
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "absolute cross-company path in a variable is refused"

echo "[97] variable holding a relative company path still fails closed"
install_fixture "indigo"
command='C=companies/otherco; cat $C/settings/x'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "relative cross-company path in a variable is refused"

echo "[98] variable holding the bound company's absolute path is allowed"
install_fixture "indigo"
command="C=$TMP/companies/indigo; cat \$C/settings/x"
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "absolute same-company path in a variable resolves and is allowed"

echo "[99] a quoted interpreter heredoc can re-expand, so it stays scanned"
# A quoted delimiter stops the OUTER shell expanding the body, but the
# interpreter can hand the same text to a shell that does. Treating such a
# body as inert source let this read another tenant.
install_fixture "indigo"
read -r -d '' command <<'PYBODY' || true
CO=otherco python3 - <<'EOF'
import os
os.system("cat companies/$CO/settings/x")
EOF
PYBODY
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "an expansion the interpreter re-expands at runtime is refused"

echo "[99a] a data-writer heredoc keeps its carve-out past an interpreter word"
# Anchoring the interpreter test to a word ANYWHERE in the header let a trailing
# comment reclassify a cat/tee data body as interpreter source.
install_fixture "indigo"
read -r -d '' command <<'PYBODY' || true
cat <<'EOF' > workspace/note.md # php
see companies/otherco for details
EOF
PYBODY
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "an interpreter word in the header does not reclassify a data body"

echo "[100] quoted interpreter heredoc naming a company still fails closed"
install_fixture "indigo"
read -r -d '' command <<'PYBODY' || true
python3 - <<'EOF'
import pathlib
print(pathlib.Path("companies/otherco/settings/x").read_text())
EOF
PYBODY
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "company path in a quoted python heredoc body is still refused"

echo "[101] unquoted interpreter heredoc stays fully scanned"
install_fixture "indigo"
read -r -d '' command <<'PYBODY' || true
python3 - <<EOF
print("$(cat companies/otherco/settings/x)")
EOF
PYBODY
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "an expanding heredoc body is still scanned for substitutions"

echo "[102] a command substitution's value cannot be bounded, so it stays closed"
# Scanning the inner command instead of the substitution text does not help:
# the shell concatenates stdout, so four individually harmless operands become
# one cross-company path.
install_fixture "indigo"
command='cat "$(printf %s companies / otherco /settings/x)"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "a substitution assembling a company path from fragments is refused"

echo "[103] command substitution reading another company still fails closed"
install_fixture "indigo"
command='bash personal/skills/rc-new/rc-new.sh --prompt "$(cat companies/otherco/settings/x)" --title "T"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "a substitution reading another company is refused"

echo "[103a] a dollar-quoted company segment is an expansion, not a literal dollar"
# `$'…'` (ANSI-C) and `$"…"` (locale) both resolve to text the shell then opens.
install_fixture "indigo"
for quoted_case in "cat companies/\$'otherco'/settings/x" 'cat companies/$"otherco"/settings/x'; do
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$quoted_case" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit 2 "$rc" "dollar-quoted company segment is refused: $quoted_case"
done

echo "[103b] an absolute value that word-splits stays unresolved"
# Unquoted, `D="/tmp companies/otherco"` splits into `/tmp` AND
# `companies/otherco/settings/x`; the leading `/tmp` must not authorize both.
install_fixture "indigo"
command='D="/tmp companies/otherco"; cat $D/settings/x'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "a word-splitting absolute value is not treated as one path"

echo "[103c] an absolute value carrying a glob stays unresolved"
install_fixture "indigo"
command='D="/tmp/*"; cat $D/settings/x'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "a glob in an absolute value is not treated as one path"

echo "[104] a denial for a path with no company segment explains itself correctly"
install_fixture ""
command='cat workspace/$1'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "an unresolved workspace operand still fails closed"
if grep -Fq 'Target company: unknown' "$TMP/err.txt"; then
  fail "a path with no company segment should not report an unknown target company"
fi
if grep -Fq 'hq-session.sh set company_slug' "$TMP/err.txt"; then
  fail "a non-company denial must not advise binding a company"
fi
if grep -Fq 'glob "' "$TMP/err.txt"; then
  fail "a non-glob denial reason must not be reported as a glob failure"
fi
grep -Fq 'No company path is involved' "$TMP/err.txt" \
  || fail "a non-company denial should say no company path is involved"

echo "[105] a dollar that cannot start an expansion is literal, not an operand"
install_fixture ""
# `$|` and a trailing `$` are literal dollars to the shell too, so a regex
# carrying them is not an unresolvable path expansion. The reported form
# (an unterminated `$(` inside the pattern) stays refused: that is invalid
# shell, and the guard cannot know what it would have expanded to.
command='grep -nE "done$|/tmp/" core/docs/readme.md'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "a regex anchor is not a path expansion"

echo "[106] a literal dollar in a pattern does not exempt the file operand"
install_fixture "indigo"
command='grep -nE "done$|/tmp/" companies/otherco/settings/x'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "the cross-company file operand beside a regex is still refused"

echo "[106a] a substitution as a REDIRECTION target still fails closed"
install_fixture "indigo"
# A redirect writes to whatever the substitution prints, so the target is
# unbounded. The token carries a slash so it reaches the path checker at all.
command='printf x > "$(cat workspace/target.txt)"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "an unresolvable redirect target is refused"

echo "[107] the literal-dollar classifier does not expand shell parameters"
# With HQ_HOOK_AGENT_* preset the hook skips the jq process substitution that
# otherwise sets $!, so a `$!` written inside a case BRACKET expression is
# parameter-expanded and `set -u` kills the hook with "unbound variable" —
# an exit 1 where a verdict was due. Every path below must still render one.
install_fixture "indigo"
for probe_case in 'grep -nE "done$|/tmp/" core/docs/readme.md:0' \
                  'cat companies/otherco/settings/x:2' \
                  'co=otherco; cat companies/$co/settings/x:2'; do
  probe_command="${probe_case%:*}"
  probe_expect="${probe_case##*:}"
  probe_rc=0
  : > "$TMP/err.txt"
  jq -cn --arg cwd "$TMP" --arg command "$probe_command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{file_path:"",command:$command}}' \
    | env HQ_HOOK_TOOL_NAME=Bash HQ_HOOK_SESSION_ID=sess-bound HQ_HOOK_CWD="$TMP" \
        HQ_HOOK_AGENT_ID="" HQ_HOOK_AGENT_TYPE="" \
        "${BASH_BIN:-bash}" "$TMP/.claude/hooks/mandatory-scope-authorizer.sh" \
        >"$TMP/out.txt" 2>"$TMP/err.txt" || probe_rc=$?
  expect_exit "$probe_expect" "$probe_rc" "preset caller identity renders a verdict for: $probe_command"
  if grep -Fq 'unbound variable' "$TMP/err.txt"; then
    fail "the hook must not die on an expanded shell parameter: $(cat "$TMP/err.txt")"
  fi
done

echo "[108] shell-variable operands that are not company paths are allowed; ambiguous ones still fail closed"
# Session logs on 2026-10-12 showed ~370 denials in one day, most of them a
# variable in an operand that is a git ref, a gh repo slug, a mktemp dir, or a
# loop over literal workspace entries. Each allowed shape is paired with a
# near miss that must stay blocked.
# `git push origin $C:refs/heads/release` is expected to block since the
# scope-loop-bypass hardening: under zsh `$C:r...` is the :r modifier, and a
# narrower rule reopened the round-7 `$p:hx` bypass. Workaround:
# `${C}:refs/heads/release` or a literal ref.
install_fixture "indigo"
mkdir -p "$TMP/workspace/worktrees/a" "$TMP/workspace/worktrees/b"
for probe_case in \
  'for w in a b; do ls workspace/worktrees/$w; done:0' \
  'for d in workspace/worktrees/*; do cat $d/manifest.json; done:0' \
  'D=$(mktemp -d); ls $D/*.dmg:0' \
  'D=$(mktemp -d -t hqbuild); cp core/docs/readme.md $D/r.md:0' \
  'git push origin $C:refs/heads/release:2' \
  'git -C workspace/worktrees/a log origin/main...$b:0' \
  'gh pr view 1 -R indigoai-us/$r:0' \
  'gh repo view indigoai-us/$r:0' \
  'gh repo delete indigoai-us/$r --yes:0' \
  'gh repo view companies/$r:2' \
  'for w in ../companies/otherco; do cat workspace/$w/settings/x; done:2' \
  'for d in companies/*; do cat $d/settings/x; done:2' \
  'for d in workspace/../companies/*; do cat $d/settings/x; done:2' \
  'ls workspace/worktrees/$w:2' \
  'D=$(mktemp -d); D=companies/otherco; ls $D/settings:2' \
  'D=$(mktemp -d -p companies/otherco); ls $D/x:2' \
  'TMPDIR=companies/otherco; D=$(mktemp -d); ls $D/x:2' \
  'cat origin/main...$b:2' \
  'cat indigoai-us/$r:2' \
  'gh pr view 1 -R indigoai-us/${p%%:*}:0' \
  'curl -s https://api.example.com/v1/$p:2' \
  'gh pr create --body-file companies/$r/x -R indigoai-us/hq:2' \
  'curl -s -o companies/$c/x https://api.example.com/$p:2' \
  'cat file://companies/$c/x:2' \
  'cat $X/settings/x:2'; do
  probe_command="${probe_case%:*}"
  probe_expect="${probe_case##*:}"
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$probe_command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit "$probe_expect" "$rc" "variable operand: $probe_command"
done
# A workspace entry that links into another company stays blocked through a
# loop value or a loop glob.
ln -s ../../companies/otherco "$TMP/workspace/worktrees/evil"
for probe_command in \
  'for w in evil; do cat workspace/worktrees/$w/settings/x; done' \
  'for d in workspace/worktrees/*; do cat $d/settings/x; done'; do
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$probe_command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit 2 "$rc" "symlinked workspace entry through a variable: $probe_command"
done

echo "[109] literal loop values under non-company roots pass even when a company folder shares the root's name"
# A company folder named like an open root (companies/workspace, companies/repos)
# made the loop expander treat workspace/worktrees/$w as that tenant's path and
# refuse every value. Near misses stay blocked.
install_fixture "indigo"
mkdir -p "$TMP/companies/workspace/settings" "$TMP/companies/repos/settings" \
  "$TMP/workspace/worktrees/a" "$TMP/workspace/worktrees/b" \
  "$TMP/repos/private/r1" "$TMP/repos/private/r2" "$TMP/companies/otherco/settings"
ln -s ../../companies/otherco "$TMP/workspace/worktrees/evil"
for probe_case in \
  'for w in a b; do ls workspace/worktrees/$w; done:0' \
  'for w in a b; do ls workspace/worktrees/$w/; done:0' \
  'for r in r1 r2; do ls repos/private/$r; done:0' \
  'for w in ../../companies/otherco; do cat workspace/worktrees/$w/settings/x; done:2' \
  'for w in ../companies/x; do ls workspace/worktrees/$w; done:2' \
  'for w in evil; do cat workspace/worktrees/$w/settings/x; done:2' \
  'for w in a; do w=../../companies/otherco; cat workspace/worktrees/$w/settings/x; done:2' \
  'for w in a; do w=evil; ls workspace/worktrees/$w; done:2' \
  'for w in "*"; do ls workspace/worktrees/$w; done:2' \
  'for w in a*; do ls workspace/worktrees/$w; done:2' \
  'for w in a b; do ls companies/workspace/$w; done:2'; do
  probe_command="${probe_case%:*}"
  probe_expect="${probe_case##*:}"
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$probe_command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit "$probe_expect" "$rc" "non-company loop: $probe_command"
done

echo "[pr-wrapper] hq-pr-create.sh body text gets the gh pr create treatment"
install_fixture "indigo"
pr_args=' --title "T" --body "see companies/otherco/settings/x"'
payload="$(jq -cn --arg cwd "$TMP" --arg command "gh pr create$pr_args" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
gh_rc="$(run_hook "$payload")"
expect_exit 0 "$gh_rc" "gh pr create body text naming another company is inert"
for wrapper in \
  'bash core/scripts/hq-pr-create.sh' \
  'bash ./core/scripts/hq-pr-create.sh' \
  'bash /abs/hq/core/scripts/hq-pr-create.sh' \
  'bash "$HQ_ROOT/core/scripts/hq-pr-create.sh"' \
  'core/scripts/hq-pr-create.sh'; do
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$wrapper$pr_args" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit "$gh_rc" "$rc" "wrapper body text matches gh pr create: $wrapper"
done
for lookalike in \
  'bash core/scripts/other.sh' \
  'bash /abs/hq/core/scripts/hq-pr-create.sh.bak'; do
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$lookalike$pr_args" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  rc="$(run_hook "$payload")"
  expect_exit 2 "$rc" "look-alike script body text is still scanned: $lookalike"
done

echo "[110] reported false-positive shapes pass; real cross-company access stays blocked"
# Feedback 36c3e8cb, 418c5be4, 903006df, d1d3b9e6, dfe10747, 7341d3f8.
install_fixture "indigo"
mkdir -p "$TMP/companies/indigo/policies" "$TMP/companies/indigo/knowledge" \
  "$TMP/workspace/reports" "$TMP/repos/private/r" "$TMP/home/Desktop"
touch "$TMP/companies/indigo/policies/a.md" "$TMP/companies/indigo/policies/b.md" \
  "$TMP/workspace/reports/r1.md" "$TMP/workspace/reports/r2.md" \
  "$TMP/companies/otherco/settings/x"
scope_110_case() {
  local expect="$1" command="$2"
  payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  scope_case_hook "$expect" "reported shape: $(printf '%s' "$command" | tr '\n' ' ')" - - "$payload"
}
# Allowed: loops over literal words, quoted heredoc text, $HOME, URLs,
# substitutions inside echo text, globs and braces under the locked company.
scope_110_case 0 'for f in r1.md r2.md; do cp workspace/reports/$f /tmp/; done'
scope_110_case 0 'for p in a b; do head -3 companies/indigo/policies/$p.md; done'
scope_110_case 0 "git -C $TMP/repos/private/r commit -q -F - <<'EOF'
remaining blocks were companies/* and companies/\$co paths
EOF"
scope_110_case 0 "python3 - <<'PY'
open(\"NOTES.md\",\"w\").write(\"see \`companies/indigo/x\` and {a,b}\")
PY"
scope_110_case 0 'ffmpeg -i $HOME/Desktop/in.mov -r 1 /tmp/frames/%03d.png'
scope_110_case 0 'ls ${HOME}/Desktop'
scope_110_case 0 'curl -s "https://example.com/x?r=$RANDOM"'
scope_110_case 0 'curl -s https://github.com/o/r/blob/main/companies/otherco/README.md'
scope_110_case 0 'echo "EXISTS: $(wc -l < workspace/reports/r1.md) lines"'
scope_110_case 0 'echo "=== r1 ($(wc -l < workspace/reports/r1.md))"'
scope_110_case 0 'cat "companies/indigo/policies/"*.md'
scope_110_case 0 'ls companies/indigo/{policies,knowledge}'
scope_110_case 0 "cd $TMP/repos/private/r && git status"
# Blocked: every route to another tenant.
scope_110_case 2 'for c in otherco; do cat companies/$c/settings/x; done'
scope_110_case 2 'for f in a b; do cat companies/otherco/settings/$f; done'
scope_110_case 2 'ls companies/*/settings'
scope_110_case 2 'ls companies/{indigo,otherco}/settings'
scope_110_case 2 'cat "companies/otherco/settings/"*'
scope_110_case 2 'cat "companies/indigo/../otherco/settings/"*'
scope_110_case 2 "python3 - <<'PY'
import os; os.system(\"cat companies/otherco/settings/x\")
PY"
scope_110_case 2 "git commit -F - <<EOF
\$(cat companies/otherco/settings/x)
EOF"
scope_110_case 2 "HOME=$TMP; cat \$HOME/companies/otherco/settings/x"
scope_110_case 2 'cat $HOME/../companies/otherco/settings/x'
scope_110_case 2 'echo "n: $(cat companies/otherco/settings/x)"'
scope_110_case 2 'echo "x $(cat $X/settings)"'
scope_110_case 2 'mkdir -p "x $(printf %s /../companies / otherco /new)"'
scope_110_case 2 'curl -o companies/otherco/settings/x https://example.com/x'
# A URL-shaped word given to a non-network program is a local path
# (`https://companies/x` opens `https:/companies/x`; a planted `https:` link
# makes that a tenant path).
scope_110_case 2 'ln -s . https: && cat https://companies/otherco/settings/x'
scope_110_case 2 'cp -r http://companies/otherco /tmp/x'
# Review C1/C2: company-segment globs that match only _template, a file,
# nothing, or a dot entry must not skip the check (bash 3.2 matches . and ..).
touch "$TMP/companies/otherco/settings/secret.yaml"
scope_110_case 2 'cat companies/_t*/../otherco/settings/secret.yaml'
scope_110_case 2 'cp companies/_t*/../otherco/settings/secret.yaml /tmp/leak'
scope_110_case 2 'echo pwn > companies/_t*/../otherco/settings/pwn'
scope_110_case 2 'cat companies/_template/../otherco/settings/secret.yaml'
scope_110_case 2 'cat companies/_templat[e]/../otherco/settings/secret.yaml'
scope_110_case 2 'cat companies/manifest.y*/../otherco/settings/secret.yaml'
scope_110_case 2 'cat companies/nomatch*/../otherco/settings/secret.yaml'
scope_110_case 2 'cat companies/nomatch*/settings/x'
scope_110_case 2 'cat companies/ind*/../otherco/settings/secret.yaml'
scope_110_case 2 'cat companies/.*/otherco/settings/secret.yaml'
scope_110_case 2 'cat companies/.?/companies/otherco/settings/secret.yaml'
scope_110_case 2 'cat companies/.[.]/companies/otherco/settings/secret.yaml'
scope_110_case 2 'cat companies/[.][.]/companies/otherco/settings/secret.yaml'
# Review I1: a substitution inside echo text is scanned like a command.
scope_110_case 2 'echo "hello world $(cd companies; cat otherco/settings/secret.yaml)"'
scope_110_case 2 'echo "x y $(cat compan""ies/otherco/settings/secret.yaml)"'
scope_110_case 2 'echo "x y $(cat compan?es/otherco/settings/secret.yaml)"'
scope_110_case 2 'echo "x y $(cat compan{ies,x}/otherco/settings/secret.yaml)"'
scope_110_case 2 'echo "a b $(cat a\ b/otherco/settings/secret.yaml)"'
scope_110_case 0 'echo "n: $(wc -l < companies/indigo/policies/a.md) lines"'
# Extended glob groups in the company segment cannot be enumerated.
scope_110_case 2 'shopt -s extglob; cat companies/!(indigo)/settings/x'
scope_110_case 2 'cat companies/@(otherco)/settings/x'
scope_110_case 2 'cat companies/(other|x)co/settings/x'
scope_110_case 2 'cat companies/^indigo/settings/x'
scope_110_case 2 'curl -o https://companies/otherco/settings/x https://example.com/x'
grep -Fq 'How to rewrite' "$TMP/err.txt" || true
scope_110_case 2 'cat $UNSET_DIR/file'
grep -Fq 'How to rewrite' "$TMP/err.txt" || fail "unresolved variable block explains how to rewrite"
scope_110_case 2 'cat companies/$(echo otherco)/settings/x'
grep -Fq 'use the Write tool instead of a Bash heredoc' "$TMP/err.txt" || fail "command substitution block points to the Write tool for file content"

echo "[111] single-company HQ: a company-segment glob resolves to the one locked tenant"
install_fixture "indigo"
rm -rf "$TMP/companies/otherco" "$TMP/companies/cmp_FIXTURE" "$TMP/companies/cmp_OTHER"
printf 'companies:\n  indigo:\n    name: Indigo\n' > "$TMP/companies/manifest.yaml"
mkdir -p "$TMP/companies/indigo/knowledge"
touch "$TMP/companies/indigo/settings/a.yaml"
scope_110_case 0 'ls companies/*/knowledge'
scope_110_case 0 'cat companies/*/settings/*.yaml'

echo "[chain-1] chained variable assignments resolve to the bound company's path"
install_fixture "indigo"
command="W=$TMP; C=\$W/companies/indigo; cat \$C/settings/x"
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 0 "$rc" "variable built from another variable resolves and is allowed"

echo "[chain-2] chained variable assignments to another company still fail closed"
install_fixture "indigo"
command="W=$TMP; C=\${W}/companies/otherco; cat \$C/settings/x"
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "chained cross-company path is refused"

echo "[chain-3] chained variable with an unresolvable base still fails closed"
install_fixture "indigo"
command='C=$W/companies/otherco; cat $C/settings/x'
payload="$(jq -cn --arg cwd "$TMP" --arg command "$command" \
  '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
rc="$(run_hook "$payload")"
expect_exit 2 "$rc" "chain with undefined base variable is refused"

echo "[112] unresolved-token false positives: each reported shape passes, its cross-company twin is blocked"
install_fixture "indigo"
mkdir -p "$TMP/companies/indigo/policies" "$TMP/companies/indigo/projects/a" \
  "$TMP/workspace/reports" "$TMP/workspace/x" "$TMP/workspace/learnings" \
  "$TMP/repos/private/r" "$TMP/home/Desktop" "$TMP/core/scripts/tests"
touch "$TMP/companies/indigo/policies/a.md" "$TMP/companies/indigo/policies/b.md" \
  "$TMP/workspace/reports/r1.md" "$TMP/workspace/reports/r2.md" \
  "$TMP/companies/otherco/settings/x"
# An unrelated `unset` no longer voids a literal binding (feedback_9095ae4c).
mkdir -p "$TMP/repos/private/demo"
scope_112_case 9095ae4c 0 'W=repos/private/demo; unset GH_TOKEN GITHUB_TOKEN; git -C $W status'
scope_112_case 9095ae4c 0 'unset GH_TOKEN; W=repos/private/demo; git -C $W status'
scope_112_case 9095ae4c 0 'W=repos/private/demo; unset -v GH_TOKEN; git -C $W status'
scope_112_case 9095ae4c 2 'W=repos/private/demo; unset W; git -C $W status'
scope_112_case 9095ae4c 2 'W=repos/private/demo; unset -v W; git -C $W status'
scope_112_case 9095ae4c 2 'W=repos/private/demo; unset -n W; git -C $W status'
scope_112_case 9095ae4c 2 'W=repos/private/demo; n=W; unset $n; git -C $W status'
scope_112_case 9095ae4c 2 'W=repos/private/demo; unset "W"; git -C $W status'
scope_112_case 9095ae4c 2 'W=repos/private/demo; unset GH_TOKEN W; git -C $W status'
scope_112_case 9095ae4c 2 'W=repos/private/demo; unset GH_TOKEN; cat companies/otherco/settings/x'
scope_112_case 9095ae4c 2 'W=companies/otherco; unset GH_TOKEN; git -C $W status'
# The same holds for a for-loop variable: an `unset` of other names before or
# inside the loop cannot change it, so the loop over literal words resolves.
scope_112_case loop-unset 0 'unset GH_TOKEN GITHUB_TOKEN; for r in repo-a repo-b; do gh pr view 1 -R example-org/$r --json state; done'
scope_112_case loop-unset 0 'unset GH_TOKEN; for d in a; do ls companies/indigo/projects/$d; done'
scope_112_case loop-unset 0 'for d in a; do unset GH_TOKEN; ls "companies/indigo/projects/$d"; done'
scope_112_case loop-unset 0 'unset -v GH_TOKEN; for r in r demo; do git -C repos/private/$r status; done'
scope_112_case loop-unset 2 'unset GH_TOKEN; for d in otherco; do cat companies/$d/settings/x; done'
scope_112_case loop-unset 2 'unset GH_TOKEN; for d in a b; do unset d; ls companies/indigo/projects/$d; done'
scope_112_case loop-unset 2 'for d in a; do unset -n d; ls companies/indigo/projects/$d; done'
scope_112_case loop-unset 2 'n=d; unset $n; for d in a; do ls companies/indigo/projects/$d; done'
scope_112_case loop-unset 2 'for d in a; do u""nset GH_TOKEN; ls companies/indigo/projects/$d; done'
scope_112_case loop-unset 2 'unset GH_TOKEN; export d; for d in a; do ls companies/indigo/projects/$d; done'
# zsh ties path/PATH, cdpath/CDPATH, fpath/FPATH and the like: unsetting one
# removes the other, so the unset touches the loop or assigned variable.
scope_112_case zsh-tied 2 'for path in indigo; do unset PATH; cat companies/otherco$path/x; done'
scope_112_case zsh-tied 2 'for cdpath in indigo; do unset CDPATH; cat companies/otherco$cdpath/x; done'
scope_112_case zsh-tied 2 'for fpath in indigo; do unset FPATH; cat companies/otherco$fpath/x; done'
scope_112_case zsh-tied 2 'for manpath in indigo; do unset MANPATH; cat companies/otherco$manpath/x; done'
scope_112_case zsh-tied 2 'for module_path in indigo; do unset MODULE_PATH; cat companies/otherco$module_path/x; done'
scope_112_case zsh-tied 2 'for PSVAR in indigo; do unset psvar; cat companies/otherco$PSVAR/x; done'
scope_112_case zsh-tied 2 'path=indigo; unset PATH; cat companies/otherco$path/x'
scope_112_case zsh-tied 2 'MAILPATH=indigo; unset mailpath; cat companies/otherco$MAILPATH/x'
scope_112_case zsh-tied 2 'fignore=indigo; unset FIGNORE; cat companies/otherco$fignore/x'
# A quoted unset or rebinding word is still that builtin to the shell.
scope_112_case 9095ae4c 2 "W=indigo; u''nset W; cat companies/otherco\$W/x"
scope_112_case 9095ae4c 2 'W=indigo; un"set" W; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; \\unset W; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 "W=indigo; r''ead W < /dev/null; cat companies/otherco\$W/x"
# A plain `unset OTHER` must not hide a quoted unset of the bound name
# (security review of PR 1675). Every quoted, escaped, or $'...' unset word
# counts as touching every name.
scope_112_case 9095ae4c 2 "W=indigo; unset FOO; u''nset W; cat companies/otherco\$W/x"
scope_112_case 9095ae4c 2 'W=indigo; unset FOO; un"set" W; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 "W=indigo; unset FOO; \$'unset' W; cat companies/otherco\$W/x"
scope_112_case 9095ae4c 2 'W=indigo; unset FOO; builtin u""nset W; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; unset FOO; \\unset W; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 "W=indigo; \$'unset' W; cat companies/otherco\$W/x"
scope_112_case 9095ae4c 2 "W=indigo; \$'\\x75nset' W; cat companies/otherco\$W/x"
scope_112_case 9095ae4c 2 "W=indigo; unset FOO; \$'\\165nset' W; cat companies/otherco\$W/x"
scope_112_case 9095ae4c 2 'W=indigo; unset FOO; $"unset" W; cat companies/otherco$W/x'
# Quoted or escaped forms of the other rebinding builtins.
scope_112_case 9095ae4c 2 'W=indigo; p""rintf -v W x; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; printf "-v" W x; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; f""or W in x; do :; done; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 "W=indigo; sel''ect W in x; do break; done; cat companies/otherco\$W/x"
scope_112_case 9095ae4c 2 'W=indigo; de"clare" W=x; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 "W=indigo; t''ypeset W=x; cat companies/otherco\$W/x"
scope_112_case 9095ae4c 2 'W=indigo; lo"cal" W=x; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; ex""port W=x; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; ma"pfile" W < /dev/null; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; read""array W < /dev/null; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; l""et W=1; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; (( W""=1 )); cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; : ${W:"="x}; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; e""val W=x; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; so""urce /tmp/x; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 "W=indigo; \$'\\x72ead' W < /dev/null; cat companies/otherco\$W/x"
# Allow cases stay allowed.
scope_112_case 9095ae4c 0 'W=/tmp; git -C $W status'
scope_112_case 9095ae4c 0 'unset FOO; git -C /tmp status'
scope_112_case 9095ae4c 0 'unset -v FOO; git -C /tmp status'
scope_112_case 9095ae4c 0 'unset -f bar; git -C /tmp status'
scope_112_case 9095ae4c 0 'W=repos/private/demo; unset FOO; git -C $W status'
# Assigning an array element rebinds the scalar (W[0] is $W).
scope_112_case 9095ae4c 2 'W=indigo; W[0]=; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; W[0]=x; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; W[00]=; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; W[0]+=; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; W[1-1]=; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; W""[0]=; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; W["0"]=; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; for f in a; do W[0]=; cat companies/otherco$W/$f; done'
scope_112_case 9095ae4c 0 'W=repos/private/demo; X[0]=a; git -C $W status'
scope_112_case 9095ae4c 0 'W=repos/private/demo; echo ${W[0]}; git -C $W status'
# A changed IFS splits an unquoted followed variable into other words.
scope_112_case 9095ae4c 2 'W=indigo; IFS=i; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; I""FS=i; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; IFS+=i; cat companies/otherco$W/x'
scope_112_case 9095ae4c 2 'W=indigo; for f in a; do IFS=i; cat companies/otherco$W/$f; done'
scope_112_case 9095ae4c 2 'W=indigo; f(){ W=; }; f; cat companies/otherco$W/x'
scope_112_case 9095ae4c 0 'W=repos/private/demo; echo "$IFS"; git -C $W status'
# Variable assigned earlier in the same command (blocked live on 2026-10-14
# with "No company path is involved").
scope_112_case 7b152dda 0 'D=workspace/x; mkdir -p $D; python3 s.py > $D/out.txt'
scope_112_case 7b152dda 0 'D=workspace/x; for f in a b; do echo $f > $D/$f.txt; done'
scope_112_case 7b152dda 0 'D=/Volumes/Shared/drive; cp workspace/x/a.pdf $D/'
scope_112_case 7b152dda 2 'D=companies/otherco; cat $D/settings/x'
scope_112_case 7b152dda 2 'D=workspace/x; D=$(cat /tmp/p); cat $D/settings/x'
scope_112_case 7b152dda 2 'D=/tmp; D=$(cat /tmp/p); cat $D/settings/x'
scope_112_case 7b152dda 2 'cat $D/settings/x; D=/tmp'
scope_112_case 7b152dda 2 'D=/tmp cat $D/settings/x'
scope_112_case 7b152dda 2 'false && D=/tmp; cat $D/settings/x'
scope_112_case 7b152dda 2 '(D=/tmp); cat $D/settings/x'
scope_112_case 7b152dda 2 'D=workspace/x; cat $D/../../companies/otherco/settings/x'
scope_112_case 7b152dda 2 'D=..; cat $D/companies/otherco/settings/x'
scope_112_case 7b152dda 2 'D=workspace/x; read D < /tmp/p; cat $D/settings/x'
scope_112_case 7b152dda 2 "echo 'x/\$D'; cat x/\$D"
scope_112_case 7b152dda 2 'echo "a; D=/tmp; b"; cat $D/settings/x'
scope_112_case 7b152dda 2 "cat > /dev/null <<EOF
D=/tmp;
EOF
cat \$D/settings/x"
scope_112_case d1d3b9e6 0 'O=workspace/x; mkdir -p $O/frames; ffmpeg -i in.mov $O/frames/%03d.png'
scope_112_case d1d3b9e6 2 'O=workspace/x; cp companies/otherco/settings/x $O/'
scope_112_case f7fa6a02 0 'R="$HOME/Runs/undrdog"; ls "$R"; mkdir -p "$R/out"'
scope_112_case f7fa6a02 0 'U=https://cdn.example.com/a.png; curl -o workspace/x/a.png "$U"'
scope_112_case f7fa6a02 2 'R="$HOME/../companies/otherco"; ls "$R/settings"'
scope_112_case 9f413cb9 0 'S=core/scripts; bash $S/identity-resolve.sh'
scope_112_case 9f413cb9 0 'curl -s "https://api.example.com/x?d=$(date +%F)"'
scope_112_case 9f413cb9 2 'curl -s "https://a.com/x?d=$(cat companies/otherco/settings/x)"'
scope_112_case 9f413cb9 2 'curl -s "https://a.com/x?d=$(cat $D)"'
scope_112_case 9f413cb9 2 'curl -o "https://a.com/$(date +%F)" companies/otherco/x'
scope_112_case 9f413cb9 2 'S=../companies/otherco; bash $S/run.sh'
# Command substitution used only as a filename suffix in a literal workspace/
# directory: only a slash-free `date +FORMAT` value is accepted.
scope_112_case 9f413cb9 0 "T=\$(date -u +%Y%m%d-%H%M%S) && printf '{}' > workspace/learnings/learn-\$T.json"
scope_112_case 9f413cb9 2 "T=\$(cat /tmp/name) && printf '{}' > workspace/learnings/learn-\$T.json"
scope_112_case 9f413cb9 2 "T=\$(date -u +%D) && printf '{}' > workspace/learnings/learn-\$T.json"
scope_112_case 9f413cb9 2 "T=\$(date +..) && cat workspace/\$T/\$T/companies/otherco/settings/x"
# Loop variables over literal lists, with ordinary multi-command loop bodies.
scope_112_case 418c5be4 0 'for f in r1.md r2.md; do echo "== $f"; cp "workspace/reports/$f" workspace/x/; done'
scope_112_case 418c5be4 2 'for f in a b; do echo "== $f"; read f < /tmp/p; cat "workspace/reports/$f/settings/x"; done'
scope_112_case 418c5be4 2 'for f in a; do :; done; for f in $(cat /tmp/p); do echo "x"; cat "workspace/reports/$f/settings/x"; done'
scope_112_case 418c5be4 2 'for t in a; do echo "$t"; eval "t=$(cat /tmp/p)"; cat core/$t/settings/x; done'
scope_112_case 418c5be4 2 'for f in r1 ../../companies/otherco/settings/x; do cat workspace/reports/$f; done'
scope_112_case dfe10747 0 'for p in a b; do echo "--- $p"; head -5 "companies/indigo/policies/$p.md"; done'
scope_112_case dfe10747 2 'for p in a b; do echo "--- $p"; head -5 "companies/otherco/settings/$p"; done'
scope_112_case 7341d3f8 0 'cd repos/private/r && for t in a b-c; do bash core/scripts/tests/$t.test.sh > /tmp/x-$t.log 2>&1; echo "$t rc=$?"; done'
scope_112_case 7341d3f8 2 'for t in a ../../companies/otherco; do echo "$t"; cat "core/$t/settings/x"; done'
scope_112_case 795b779b 0 'for u in https://a.com/x https://b.com/y; do curl -s "$u" -o /dev/null; done'
scope_112_case 795b779b 2 'for u in https://a.com/x; do curl "$u" -o companies/otherco/x; done'
# A glob under the locked company that matches nothing.
scope_112_case f80fadbc 0 'ls companies/indigo/projects/*plaid*'
scope_112_case f80fadbc 2 'ls companies/otherco/*nomatch*'
scope_112_case f80fadbc 2 'ls companies/indigo/projects/*nomatch*/../../../otherco/settings/x'
# A leading literal cd sets where the glob expands (payload cwd elsewhere).
scope_112_case ba7d8286 0 "cd $TMP; grep -l -i -E 'x|y' companies/indigo/policies/*.md | head" "$TMP/workspace/reports"
scope_112_case ba7d8286 2 "cd $TMP; grep -l x companies/otherco/settings/*" "$TMP/workspace/reports"
scope_112_case ba7d8286 0 'P=companies/indigo/policies; grep -l x $P/*.md'
scope_112_case ba7d8286 0 'echo "count: $(ls companies/indigo/policies | wc -l)"'
scope_112_case ba7d8286 0 'git show origin/feature:companies/indigo/policies/a.md'
scope_112_case ba7d8286 2 'git show origin/main:companies/otherco/settings/x'
scope_112_case ba7d8286 2 'echo "$(cat companies/otherco/settings/x)"'
# Interpreter heredoc bodies: string literals are text, the write target is
# what matters; a company path in the code is still checked.
scope_112_case 903006df 0 "python3 - <<'EOF'
open('workspace/x/NOTES.md','w').write(\"see \`companies/indigo/x\` and \`../foo/bar\`\")
EOF"
scope_112_case 903006df 2 "python3 - <<'EOF'
open('workspace/x/NOTES.md','w').write(\"see \`companies/otherco/x\` and \`../foo/bar\`\")
EOF"
scope_112_case 7a36b2de 0 "python3 - <<'EOF'
import json
json.dump({\"src\":\"companies/indigo/x\"}, open('workspace/x/o.json','w'))
EOF"
scope_112_case 7a36b2de 2 "python3 - <<'EOF'
import json
json.dump({\"src\":open(\"companies/otherco/settings/x\").read()}, open('workspace/x/o.json','w'))
EOF"
scope_112_case 7a36b2de 2 "python3 - <<'EOF'
print(open('companies/otherco/settings/x').read())
EOF"

echo "[113] remaining false positives A-I: each reported shape passes; the same shape aimed at another company or an unproven path is blocked"
install_fixture "indigo"
mkdir -p "$TMP/companies/indigo/knowledge" "$TMP/companies/indigo/policies" \
  "$TMP/workspace/tmp" "$TMP/repos/private/app"
touch "$TMP/companies/indigo/knowledge/a.md" "$TMP/companies/indigo/knowledge/k.md" \
  "$TMP/companies/otherco/settings/x" "$TMP/workspace/tmp/f.txt" "$TMP/workspace/tmp/a.json"
BT='`'
# A. Quoted python/node heredoc: adjacent string literals with no space after
# the comma reach the scanner as one glued word.
scope_112_case 1d7cb682 0 "python3 - <<'EOF'
print('a','see ${BT}src/x${BT}')
EOF"
scope_112_case 1d7cb682 0 "python3 - <<'EOF'
print(\"a\",\"see ${BT}src/x${BT}\")
EOF"
scope_112_case 1d7cb682 0 "python3 - <<'EOF'
print('CPM','per \$1k/day')
EOF"
scope_112_case 955aaf79 0 "python3 - <<'EOF'
p='workspace/tmp/STATUS.md'
s=open(p).read().replace('old','new, see ${BT}src/lib/x.ts${BT}')
open(p,'w').write(s)
EOF"
scope_112_case 955aaf79 0 "python3 - <<'EOF'
p='workspace/tmp/STATUS.md'
s=open(p).read().replace('- [ ] e2e','- [x] e2e (see ${BT}workspace/tmp/e2e/out.txt${BT})')
open(p,'w').write(s)
EOF"
scope_112_case 0b5584d8 0 "python3 - <<'EOF'
p='companies/indigo/knowledge/a.md'
s=open(p).read().replace('cap','\$30k/mo per ${BT}src/budget${BT}')
open(p,'w').write(s)
EOF"
scope_112_case 12c61d48 0 "python3 - <<'EOF'
p='companies/indigo/knowledge/a.md'
s=open(p).read().replace('x','see ${BT}projects/site${BT}')
open(p,'w').write(s)
EOF"
scope_112_case 75ed6c47 0 "python3 - <<'EOF'
p='repos/private/app/tests/a.test.ts'
s=open(p).read().replace('foo','${BT}\${x}/bar${BT}')
open(p,'w').write(s)
EOF"
scope_112_case 33d5d3ac 0 "python3 - <<'EOF'
p='workspace/tmp/README.md'
s=open(p).read().replace('x','see ${BT}docs/setup.md${BT}')
open(p,'w').write(s)
EOF"
scope_112_case 1d7cb682 2 "python3 - <<'EOF'
print('a','see ${BT}companies/otherco/settings/x${BT}')
EOF"
scope_112_case 1d7cb682 2 "python3 - <<'EOF'
open('a','w');open('companies/otherco/settings/x','w').write('x')
EOF"
scope_112_case 1d7cb682 2 "python3 - <<'EOF'
print('a','\$1companies/otherco/settings/x')
EOF"
# A body that can run a shell command expands \$D from the environment, so
# an unproven variable there stays blocked, glued or not, in single quotes
# or double quotes.
scope_112_case 955aaf79 2 "python3 - <<'EOF'
import os
os.system('cp x,'+'y \$D/out')
EOF"
scope_112_case 955aaf79 2 "python3 - <<'EOF'
import os
os.system('cp','a \$D/out')
EOF"
scope_112_case 955aaf79 2 "python3 - <<'EOF'
import os
os.system('cp a \$D/out')
EOF"
scope_112_case 955aaf79 2 "python3 - <<'EOF'
import subprocess
subprocess.run(\"cp a \$D/out\", shell=True)
EOF"
scope_112_case 955aaf79 2 "python3 - <<'EOF'
import os
os.system('cat x \${D}/y')
EOF"
scope_112_case ad054167 2 "node - <<'EOF'
const b='x';
require('fs').writeFileSync(${BT}workspace/tmp/\${b}.txt${BT},'y');
EOF"
# B. \$(cat <path>) as the whole value of a data option.
scope_112_case ad054167 0 'hq integrations call x --json "$(cat workspace/tmp/a.json)"'
scope_112_case ad054167 0 'hq integrations call x --json="$(cat workspace/tmp/a.json)"'
scope_112_case 96a2f307 0 'hq integrations call notion search --json "$(cat /tmp/body.json)"'
scope_112_case ba02f6fc 0 'D=workspace/tmp/gql; curl -s -d "$(cat $D/page-create.gql)" https://api.example.com/graphql'
scope_112_case ad054167 2 'hq integrations call x --json "$(cat companies/otherco/settings/x)"'
scope_112_case ad054167 2 "hq integrations call x --json \"\$(cat co'mpanies'/otherco/settings/x)\""
scope_112_case ba02f6fc 2 'curl -s -d "$(cat $D/page-create.gql)" https://api.example.com/graphql'
scope_112_case ba02f6fc 2 'D=companies/otherco/settings; curl -d "$(cat $D/x)" https://a.example.com'
scope_112_case ad054167 2 'cat "$(cat workspace/tmp/p.txt)"'
scope_112_case ad054167 2 'cp workspace/tmp/a "$(cat workspace/tmp/p.txt)"'
scope_112_case ad054167 2 'hq integrations call x --json "$(bash workspace/tmp/s.sh)"'
scope_112_case ad054167 2 'hq integrations call x --json "$(cat $(cat workspace/tmp/p))"'
# `-d` is a directory for unzip and mktemp: the value is a write target there.
scope_112_case ba02f6fc 2 'unzip -o workspace/tmp/a.zip -d "$(cat workspace/tmp/p.txt)"'
scope_112_case ba02f6fc 2 'mktemp -d "$(cat workspace/tmp/p.txt)"'
# C. sed script operand carrying \$(...) that prints a line number or a date.
scope_112_case 2ec4335f 0 'sed -n "$(grep -n start workspace/tmp/f.txt | cut -d: -f1),\$p" workspace/tmp/f.txt'
scope_112_case 2b0a75a8 0 "sed -n \"\$(grep -n 'start' workspace/tmp/f.txt | cut -d: -f1),\\\$p\" workspace/tmp/f.txt"
scope_112_case 659e3a69 0 "sed -n \"\$(grep -n 'describe' repos/private/app/a.test.ts | head -1 | cut -d: -f1),+40p\" repos/private/app/a.test.ts"
scope_112_case d2eb8839 0 "sed -i '' \"s/DATE/\$(date +%F)/\" companies/indigo/knowledge/a.md"
scope_112_case d2eb8839 0 'sed -e "s/DATE/$(date +%F)/" workspace/tmp/f.txt'
scope_112_case 2b0a75a8 0 'sed -n "$(wc -l < workspace/tmp/f.txt)p" workspace/tmp/f.txt'
scope_112_case 2ec4335f 2 'sed -n "$(grep -n start workspace/tmp/f.txt | cut -d: -f1),\$p" companies/otherco/settings/x'
scope_112_case 2ec4335f 2 'sed -n "$(grep -n start companies/otherco/settings/x | cut -d: -f1),\$p" workspace/tmp/f.txt'
scope_112_case 2ec4335f 2 'sed -n "$(grep -n s $D/f.txt | cut -d: -f1),\$p" workspace/tmp/f.txt'
scope_112_case d2eb8839 2 'sed "s/DATE/$(date +%F)/w $D/out" workspace/tmp/f.txt'
scope_112_case d2eb8839 2 'sed "s/x/$(date +%F)/e" workspace/tmp/f.txt'
scope_112_case 2b0a75a8 2 'sed -n "$(cat workspace/tmp/script)" workspace/tmp/f.txt'
scope_112_case 2b0a75a8 2 'sed -n "$(head -1 workspace/tmp/f.txt),\$p" workspace/tmp/f.txt'
scope_112_case 2b0a75a8 2 'sed -n "$(grep -n s workspace/tmp/f.txt | cut -d: -f1),$p" workspace/tmp/f.txt'
scope_112_case 2b0a75a8 2 'sed -n "$(grep -rn s workspace/tmp | cut -d: -f1),\$p" workspace/tmp/f.txt'
# D. git range and loop variables inside a substitution in echo text.
scope_112_case 996a8953 0 'echo "n: $(git -C repos/private/app log --oneline origin/main..HEAD | wc -l)"'
scope_112_case 996a8953 0 'echo "ahead: $(git -C repos/private/app rev-list --count origin/main..HEAD)"'
# Expected block since the scope-loop-bypass hardening: `$c:c...` is the zsh
# :c modifier; the narrower rule reopened the round-7 `$p:hx` bypass.
# Workaround: `${c}:core/core.yaml`.
scope_112_case 996a8953 2 'S=repos/private/app; for c in a b; do echo "$c $(git -C $S show $c:core/core.yaml | grep hqVersion)"; done'
scope_112_case 996a8953 0 'D=workspace/tmp; for on in a b; do echo "x $(bash $D/x.sh $on)"; done'
scope_112_case 996a8953 2 'echo "v: $(git -C repos/private/app show origin/main:companies/otherco/settings/x)"'
scope_112_case 996a8953 2 'for c in a b; do echo "$c $(cat companies/otherco/settings/$c)"; done'
scope_112_case 996a8953 2 'for c in ../companies/otherco; do echo "$c $(cat workspace/$c/settings/x)"; done'
scope_112_case 996a8953 2 'echo "x $(cat $D/y)"'
scope_112_case 996a8953 2 'echo "x $(cat $D)"'
scope_112_case 996a8953 2 'echo "$c $(cat $c/settings/x)"'
scope_112_case 996a8953 2 'echo "x $(cat workspace/../companies/otherco/settings/x)"'
# Printed text piped into a shell is run, so it is not prose.
scope_112_case 996a8953 2 'echo "cat $X/y" | sh'
# E. Message text option with a \$ word and a slash word.
scope_112_case 39160c71 0 'hq pm add-note --text "see src/app and $PRICE notes"'
scope_112_case 39160c71 0 'hq pm add-note --text "Moved build/ to dist/; see src/app and $PRICE notes"'
scope_112_case 996a8953 0 'bash core/scripts/handoff-finalize.sh --summary "Fixed $VAR and src/lib/x handling"'
scope_112_case 39160c71 2 'hq pm add-note --text "Moved $X/foo to bar"'
scope_112_case 39160c71 2 'hq pm add-note --text "see companies/$X/notes"'
scope_112_case 39160c71 2 'hq pm add-note --text "see companies/otherco/settings/x and $P"'
scope_112_case 39160c71 2 'hq pm add-note --text "see $(cat workspace/tmp/p)/x now"'
scope_112_case 39160c71 2 'git -C repos/private/app commit -m "fix $X/y handling"'
scope_112_case 39160c71 2 'mkdir -p "a $X/b"'
scope_112_case 39160c71 2 'cp workspace/tmp/a "see $X/foo"'
# F. Quoted assignment value with a space, used only inside double quotes.
scope_112_case 045c9d11 0 'L="/Volumes/Shared/My Drive/out"; cp workspace/tmp/a.pdf "$L/"'
scope_112_case 045c9d11 0 'L="$HOME/Library/CloudStorage/GoogleDrive-x/My Drive/out"; cp workspace/tmp/a.pdf "$L/"'
scope_112_case 045c9d11 0 'L="/Volumes/Shared/My Drive/out"; cp workspace/tmp/a.pdf "$L/a.pdf"'
scope_112_case 045c9d11 2 'L="/tmp companies/otherco/settings"; cat $L/x'
scope_112_case 045c9d11 2 'L="/tmp companies/otherco/settings"; ls "$L/"; cat $L/x'
scope_112_case 045c9d11 2 'L="companies/otherco/settings/my dir"; cp workspace/tmp/a "$L/"'
scope_112_case 045c9d11 2 "L=\"$TMP/companies/otherco/settings/my dir\"; cp workspace/tmp/a \"\$L/\""
scope_112_case 045c9d11 2 'L="/x y/../../companies/otherco"; cp workspace/tmp/a "$L/settings/"'
# G. mktemp TEMPLATE / -p DIR, a literal suffix, a $(date) fragment.
scope_112_case 4da1b5ba 0 'D=$(mktemp -d /tmp/dl.XXXXXX); curl -sL -o "$D/f.zip" https://example.com/f.zip'
scope_112_case 4da1b5ba 0 "F=\$(mktemp workspace/tmp/deficiencies.XXXXXX)
cat > \"\$F\" <<'EOF'
[]
EOF"
scope_112_case 4da1b5ba 0 'D=$(mktemp -d -p /tmp dl.XXXXXX); ls $D'
scope_112_case ba02f6fc 0 'T=$(mktemp -d)/theme; ls $T/layout'
scope_112_case ba02f6fc 0 'T=/tmp/theme-$(date +%s); mkdir -p $T/layout'
scope_112_case 4da1b5ba 2 'D=$(mktemp -d companies/otherco/settings/x.XXXX); cp workspace/tmp/a $D/'
scope_112_case 4da1b5ba 2 'D=$(mktemp -d -p companies/otherco/settings x.XXXX); cp workspace/tmp/a $D/'
scope_112_case 4da1b5ba 2 'D=$(mktemp -d /tmp/../x.XXXX); cp workspace/tmp/a $D/../companies/otherco/settings/'
scope_112_case 4da1b5ba 2 'D=$(mktemp -d $P/x.XXXX); cp workspace/tmp/a $D/'
scope_112_case ba02f6fc 2 'T=$(mktemp -d)/../companies/otherco; ls $T/settings'
scope_112_case ba02f6fc 2 'T=companies/otherco/x-$(date +%s); mkdir -p $T/layout'
scope_112_case ba02f6fc 2 'T=/tmp/theme-$(cat /tmp/p); mkdir -p $T/layout'
scope_112_case ba02f6fc 2 'T=/tmp/theme-$(date +%D); mkdir -p $T/layout'
# H. Quoted proven variable followed by a glob.
scope_112_case 7abb4692 0 'D=companies/indigo/knowledge; grep -l foo "$D"/*.md'
scope_112_case 7abb4692 0 'D=companies/indigo/knowledge; grep -l foo "$D/"*.md'
scope_112_case 7abb4692 0 'D=companies/indigo/knowledge; grep -l foo "${D}"/*.md'
scope_112_case 7abb4692 2 'D=companies/otherco/settings; grep -l foo "$D"/*'
scope_112_case 7abb4692 2 'D=companies/otherco/settings; grep -l foo "$D/"*'
scope_112_case 7abb4692 2 'grep -l foo "$D"/*.md'
# A proven variable plus `..` plus a glob reached another company on main
# (quoted and unquoted): the expanded glob is now checked match by match.
scope_112_case 7abb4692 2 'D=companies/indigo/knowledge; grep -l foo "$D"/../../otherco/settings/*'
scope_112_case 7abb4692 2 'D=companies/indigo/knowledge; grep -l foo $D/../../otherco/settings/*'
# I. Proven variable as the company segment.
scope_112_case 66a83d7d 0 "CO=indigo; cat > companies/\$CO/knowledge/x.md <<'EOF'
hello
EOF"
scope_112_case 66a83d7d 0 "CO=indigo; cat > workspace/tmp/x.md <<EOF
see companies/\${CO}/knowledge/x.md
EOF"
scope_112_case 66a83d7d 0 'CO=indigo; echo hi > companies/$CO/knowledge/x.md'
scope_112_case 66a83d7d 2 "CO=otherco; cat > companies/\$CO/settings/x.md <<'EOF'
hello
EOF"
scope_112_case 66a83d7d 2 'CO=otherco; echo hi > companies/$CO/settings/x.md'
scope_112_case 66a83d7d 2 "cat > companies/\$CO/settings/x.md <<'EOF'
hello
EOF"
scope_112_case 66a83d7d 2 'CO=indigo; CO=otherco; echo hi > companies/$CO/settings/x.md'
scope_112_case 66a83d7d 2 'CO=indigo/../otherco; echo hi > companies/$CO/settings/x.md'
scope_112_case 66a83d7d 2 'false && CO=indigo; echo hi > companies/$CO/settings/x.md'
scope_112_case 66a83d7d 2 'CO=indigo cat companies/$CO/knowledge/a.md'
scope_112_case 66a83d7d 2 "CO=otherco; cat > workspace/tmp/x.md <<EOF
see \$(cat companies/\${CO}/settings/x)
EOF"
# K. A double-quoted remote command runs \$(...) locally: still blocked, and
# the message says to use single quotes.
scope_112_case 2ec4335f 0 "hq outposts exec box -- 'cat \$(ls -d /srv/app/releases/* | tail -1)/VERSION'"
scope_112_case 2ec4335f 2 'ssh box "cat $(ls -d /srv/app/releases/* | tail -1)/VERSION"'
scope_112_case 2ec4335f 2 'hq outposts exec box -- "cat $(ls -d /srv/app/releases/* | tail -1)/VERSION"'
grep -Fq 'wrap it in single quotes' "$TMP/err.txt" \
  || fail "a double-quoted remote command block should suggest single quotes"

echo "[114] sweep-1 follow-ups: dollar amounts in heredoc strings, \$(cat) message values, \$(ls DIR) loops, absolute loop roots, labelled echo text"
install_fixture "indigo"
mkdir -p "$TMP/companies/indigo/knowledge" "$TMP/companies/indigo/projects/alpha" \
  "$TMP/workspace/tmp" "$TMP/workspace/threads/.handoff-tmp" "$TMP/workspace/worktrees/a" \
  "$TMP/workspace/names/otherco" "$TMP/repos/private/app" "$TMP/repos/public"
touch "$TMP/companies/indigo/knowledge/k.md" "$TMP/companies/indigo/projects/alpha/README.md" \
  "$TMP/companies/otherco/settings/a.md" "$TMP/workspace/tmp/msg.md" "$TMP/workspace/tmp/summary.md"
ln -s ../../companies/otherco "$TMP/repos/public/otherlink"
ln -s ../companies/otherco "$TMP/workspace/olink"
# feedback_13e0b6e7: a dollar amount glued to another string literal in a
# python/node heredoc that cannot reach a shell is text, not a path.
scope_112_case 13e0b6e7 0 "python3 - <<'EOF'
s='x'.replace('a','\$49/mo')
EOF"
scope_112_case 13e0b6e7 0 "python3 - <<'EOF'
p='companies/indigo/knowledge/k.md'
s=open(p).read().replace('\$39/mo','\$49/mo')
open(p,'w').write(s)
EOF"
scope_112_case 13e0b6e7 0 "python3 - <<'EOF'
s='x'.replace('\$39/mo', '\$49/mo')
EOF"
scope_112_case 13e0b6e7 0 "node - <<'EOF'
const s='x'.replace('a','\$49/mo')
EOF"
# An escaped \$ in double-quoted message text is a literal dollar sign.
scope_112_case 13e0b6e7 0 'hq pm add-note --text "Pro is \$49/mo now"'
scope_112_case 13e0b6e7 2 "python3 - <<'EOF'
open('companies/otherco/settings/a.md','w').write('\$49/mo')
EOF"
scope_112_case 13e0b6e7 2 "python3 - <<'EOF'
s='x'.replace('a','\$49/mo');open('x','w').write(open('companies/otherco/settings/a.md').read())
EOF"
scope_112_case 13e0b6e7 2 "python3 - <<'EOF'
import os;os.system('cp a \$D/x,y')
EOF"
scope_112_case 13e0b6e7 2 'hq pm add-note --text "Pro is $D/mo now"'
scope_112_case 13e0b6e7 2 'hq pm add-note --text "Pro \$D/mo and $D/mo"'
# feedback_993a28e7: "$(cat <file>)" as hq agents message text and as a
# handoff-finalize.sh text or JSON value.
scope_112_case 993a28e7 0 'hq agents message jacob "$(cat workspace/tmp/msg.md)" --company indigo'
scope_112_case 993a28e7 0 'hq agents msg --company indigo jacob "$(cat workspace/tmp/msg.md)"'
scope_112_case 993a28e7 0 'core/scripts/handoff-finalize.sh --title t --summary "$(cat workspace/tmp/summary.md)" --slug s'
scope_112_case 993a28e7 0 'bash core/scripts/handoff-finalize.sh --title t --summary "$(cat workspace/tmp/summary.md)" --slug s'
scope_112_case 993a28e7 0 'core/scripts/handoff-finalize.sh --title t --summary s --learnings-json "$(cat workspace/threads/.handoff-tmp/l.json)" --slug s'
scope_112_case 993a28e7 0 'core/scripts/handoff-finalize.sh --title t --summary s --next-steps-json "$(cat workspace/threads/.handoff-tmp/n.json)" --slug s'
scope_112_case 993a28e7 2 'hq agents message jacob "$(cat companies/otherco/settings/a.md)"'
scope_112_case 993a28e7 2 'core/scripts/handoff-finalize.sh --title t --summary "$(cat companies/otherco/settings/a.md)" --slug s'
scope_112_case 993a28e7 2 'hq agents message jacob "$(cat $D/x.md)"'
scope_112_case 993a28e7 2 'hq agents message jacob "$(cp workspace/tmp/msg.md companies/otherco/settings/b.md)"'
scope_112_case 993a28e7 2 'hq agents message --company "$(cat $D/x)" jacob hi'
scope_112_case 993a28e7 2 'hq agents message "$(cat $D/x)" hi'
scope_112_case 993a28e7 2 'core/scripts/handoff-finalize.sh --title t --summary s --deficiencies-json "$(cat $D/x)"'
# feedback_decb4125: for r in $(ls DIR) binds r to DIR's entries, like DIR/*.
scope_112_case decb4125 0 'for r in $(ls repos/private); do git -C repos/private/$r status --short; done'
scope_112_case decb4125 0 'for r in $(ls -1 repos/private); do git -C repos/private/$r status --short; done'
scope_112_case decb4125 0 'for p in $(ls companies/indigo/projects); do cat companies/indigo/projects/$p/README.md; done'
scope_112_case decb4125 2 'for p in $(ls companies/otherco); do cat companies/otherco/$p/a.md; done'
scope_112_case decb4125 2 'for p in $(ls companies); do cat companies/$p/settings/a.md; done'
scope_112_case decb4125 2 'for r in $(ls -R companies/indigo); do cat companies/indigo/$r; done'
scope_112_case decb4125 2 'for r in $(ls -a companies/indigo/projects); do cat companies/indigo/projects/$r/x; done'
scope_112_case decb4125 2 'for r in $(ls repos/public/otherlink); do cat repos/public/otherlink/$r; done'
scope_112_case decb4125 2 'for c in $(ls workspace/names); do cat companies/$c/settings/a.md; done'
scope_112_case decb4125 2 'for r in $(ls repos/private companies/otherco); do cat repos/private/$r; done'
scope_112_case decb4125 2 'for r in $(ls repos/private | sed s,^,x,); do cat repos/private/$r; done'
# An absolute loop root assigned in the same command (the form the guard's
# own rewrite hint recommends).
scope_112_case decb4125 0 "W=$TMP/workspace/worktrees; for n in a b; do cat \$W/\$n; done"
scope_112_case decb4125 0 "W=$TMP/workspace/worktrees; for n in a b c; do git worktree remove \$W/\$n; done"
scope_112_case decb4125 2 "W=$TMP/workspace; for n in ../companies/otherco; do cat \$W/\$n/settings/a.md; done"
scope_112_case decb4125 2 "W=$TMP/workspace/worktrees; for n in a b; do echo x > \$W/\$n/\$m; done"
scope_112_case decb4125 2 "W=$TMP/workspace/olink; for n in settings; do cat \$W/\$n/a.md; done"
scope_112_case decb4125 2 'for n in a b; do echo hi > $W/$n; done'
# A loop variable as a "label:" lead in echo text with a $(grep) count.
scope_112_case decb4125 0 "W=$TMP/workspace/worktrees; for s in a b; do echo \"\$s: \$(grep -c x \$W/\$s.md)\"; done"
scope_112_case decb4125 0 'W=companies/indigo/projects; for s in alpha beta; do echo "$s: $(grep -c x $W/$s/README.md)"; done'
scope_112_case decb4125 2 'W=companies/otherco/settings; for s in a b; do echo "$s: $(grep -c x $W/$s.md)"; done'
scope_112_case decb4125 2 'W=companies/indigo; for s in ../otherco/settings/a; do echo "$s: $(grep -c x $W/$s.md)"; done'
scope_112_case decb4125 2 'for s in a b; do echo "$s: $(grep -c x $D/$s.md)"; done'
scope_112_case decb4125 2 'for s in a b; do echo "$s: x" > $D/$s.md; done'

echo "[115] feedback_436da6e9: a literal-only printf as a data-option value and a grep -c count in a sed address"
install_fixture "indigo"
mkdir -p "$TMP/repos/private/theme" "$TMP/workspace/tmp"
touch "$TMP/repos/private/theme/a.liquid" "$TMP/workspace/tmp/body.md" "$TMP/companies/otherco/settings/a.md"
scope_112_case 436da6e9 0 "gh pr create -R o/r --title t --body \"\$(printf 'Fixes header\\n\\nSee sections/header.liquid')\""
scope_112_case 436da6e9 0 "gh pr create -R o/r --title t --body \"\$(printf '%s\\n' 'Summary' '- updated sections/header.liquid')\""
scope_112_case 436da6e9 0 "gh pr create -R o/r --title t --body=\"\$(printf 'Fixes x\\nSee a/b')\""
scope_112_case 436da6e9 0 "sed -n \"1,\$(grep -c x repos/private/theme/a.liquid)p\" repos/private/theme/a.liquid"
scope_112_case 436da6e9 2 "gh pr create -R o/r --title t --body \"\$(printf '%s' \"\$(cat companies/otherco/settings/a.md)\")\""
scope_112_case 436da6e9 2 "gh pr create -R o/r --title t --body \"\$(printf 'x' > companies/otherco/settings/b.md)\""
scope_112_case 436da6e9 2 "gh pr create -R o/r --title t --body \"\$(printf '%s' \$D/x)\""
scope_112_case 436da6e9 2 "gh pr create -R o/r --title t --body \"\$(printf '%s' \"\$D/x\")\""
scope_112_case 436da6e9 2 "gh pr create -R o/r --title t --body \"\$(printf 'a' \$(cat \$D/x))\""
scope_112_case 436da6e9 2 "gh pr create -R o/r --title t --body \"\$(printf 'a/b')\"; cat \$(printf a/b)/\$D"
scope_112_case 436da6e9 2 "cp workspace/tmp/body.md \"\$(printf '%s' \$D)/b\""
scope_112_case 436da6e9 2 "cat \"\$(printf 'x/y')\" \$D/z"
scope_112_case 436da6e9 2 "sed -n \"1,\$(grep -c x repos/private/theme/a.liquid workspace/tmp/body.md)p\" repos/private/theme/a.liquid"
scope_112_case 436da6e9 2 "sed -n \"1,\$(grep -cl x repos/private/theme/a.liquid)p\" repos/private/theme/a.liquid"
scope_112_case 436da6e9 2 "sed -n \"1,\$(grep -c x companies/otherco/settings/a.md)p\" repos/private/theme/a.liquid"
scope_112_case 436da6e9 2 "sed -n \"1,\$(grep -c x \$D/a.md)p\" repos/private/theme/a.liquid"

echo "[116] feedback_b06e9db7: an f-string field after a literal bound-company path inside a quoted python -c program"
install_fixture "indigo"
mkdir -p "$TMP/companies/indigo/projects/alpha"
touch "$TMP/companies/otherco/settings/a.md"
scope_112_case b06e9db7 0 "python3 -c \"d='2026-10-16'; open(f'companies/indigo/projects/alpha/report-{d}.md','w').write('x')\""
scope_112_case b06e9db7 0 "python3 -c \"t=5; open(f'companies/indigo/projects/alpha/{t}/r.md','w').write(f'Total {t} per month')\""
scope_112_case b06e9db7 0 "python3 -c 'd=1; open(f\"companies/indigo/projects/alpha/r-{d}.md\",\"w\").write(f\"\${d}/mo\")'"
scope_112_case b06e9db7 0 "cat > companies/indigo/projects/alpha/q.sql <<'EOF'
SELECT id FROM orders WHERE note LIKE '\$%' AND path = 'a/b';
EOF"
scope_112_case b06e9db7 2 "python3 -c \"d=1; open(f'companies/otherco/settings/r-{d}.md','w').write('x')\""
scope_112_case b06e9db7 2 "python3 -c \"c='otherco'; open(f'companies/{c}/settings/x','w')\""
scope_112_case b06e9db7 2 "python3 -c \"c='co'; open(f'companies/other{c}/settings/x','w')\""
scope_112_case b06e9db7 2 "python3 -c \"d=1; open(f'companies/indigo/projects/alpha/../../../otherco/settings/{d}.md','w')\""
scope_112_case b06e9db7 2 "python3 -c \"m='../../../otherco/settings'; open(f'companies/indigo/projects/alpha/{m}/x.md','w')\""
scope_112_case b06e9db7 2 "python3 -c \"d=1; open(f'companies/indigo/projects/alpha/{d}.md','w'); open('x/../y')\""
scope_112_case b06e9db7 2 "python3 -c \"open(f'companies/indigo/projects/alpha/\$(cat \$D)/{d}','w')\""
scope_112_case b06e9db7 2 "cat > companies/otherco/settings/q.sql <<'EOF'
select 1;
EOF"

echo "[117] feedback_a6d1ddf3: an http(s) URL with a loop variable, given to curl/wget inside a for loop body"
install_fixture "indigo"
mkdir -p "$TMP/companies/indigo/projects/alpha"
scope_112_case a6d1ddf3 0 'for n in 1 2 3; do curl -s "https://shop.example.com/products/x?preview=$n" -o /dev/null; done'
scope_112_case a6d1ddf3 0 'for n in 1 2; do curl -s https://shop.example.com/?p=$n -o /dev/null; done'
scope_112_case a6d1ddf3 0 'for n in 1 2; do wget -q -O /dev/null "https://shop.example.com/?p=$n"; done'
scope_112_case a6d1ddf3 0 'for n in 1 2; do curl -s "https://shop.example.com/?p=$n" -o companies/indigo/projects/alpha/p$n.html; done'
scope_112_case a6d1ddf3 2 'for n in 1; do cat "https://x/?p=$n"; done'
scope_112_case a6d1ddf3 2 'for n in 1; do curl -s "https://shop.example.com/?p=$n" -o $D/out.html; done'
scope_112_case a6d1ddf3 2 'for n in 1; do curl -s "https://shop.example.com/?p=$n" -o companies/otherco/settings/x; done'

echo "[117a] feedback_07a4fda9: curl -w/--write-out format strings are not paths; @file still is"
install_fixture "indigo"
scope_112_case 07a4fda9 0 'curl -s -w "== /$p code=%{http_code}" https://example.com/'
scope_112_case 07a4fda9 0 'for p in a b; do curl -s -w "== /$p code=%{http_code}" https://example.com/$p; done'
scope_112_case 07a4fda9 0 'curl -s --write-out "== /$p code=%{http_code}\\n" https://example.com/'
scope_112_case 07a4fda9 0 'curl -s --write-out="time=%{time_total} path=/$p" https://example.com/'
scope_112_case 07a4fda9 2 'curl -s -w @companies/otherco/settings/x https://example.com/'
scope_112_case 07a4fda9 2 'curl -s --write-out=@companies/otherco/settings/x https://example.com/'
scope_112_case 07a4fda9 2 'curl -s -w "$(cat companies/otherco/settings/x)" https://example.com/'
scope_112_case 07a4fda9 2 'curl -s -w "== /$p" -o companies/otherco/settings/x https://example.com/'
# PR 1544 review 5609007801: %output{FILE} makes curl write the format to
# FILE. A FILE split by an unset variable reached companies/otherco; the
# directive is now refused outright. A plain %{http_code} format still passes.
scope_112_case pr1544wo 2 'curl -s -o /dev/null -w "%output{compan${p}ies/other${p}co/settings/pwn.txt}PWNED" https://example.com'
scope_112_case pr1544wo 2 'curl -s -o /dev/null -w "%output{>>compan${p}ies/other${p}co/settings/pwn.txt}PWNED" https://example.com'
scope_112_case pr1544wo 2 'curl -s -o /dev/null --write-out="%output{companies/indigo/projects/alpha/code.txt}%{http_code}" https://example.com'
scope_112_case pr1544wo 2 'curl -s -o /dev/null -w "%OUT${x}PUT{compan${p}ies/otherco/settings/pwn.txt}x" https://example.com'
scope_112_case pr1544wo 0 "curl -s -o /dev/null -w '%{http_code}' https://example.com"
scope_112_case pr1544wo 0 'curl -s -o /dev/null -w "%{http_code} output=%{size_download}" https://example.com'
# No command head: assignment-only and a bare loop must return 1 from the
# curl -w helper without crashing under set -u.
scope_112_case 07a4fda9 0 'fmt="== /$p code=%{http_code}"'
scope_112_case 07a4fda9 0 'for p in a b; do :; done'

echo "[118] feedback_34ab4b26: a bare . argument in a loop body is data, not the dot-source command"
install_fixture "indigo"
mkdir -p "$TMP/workspace/orchestrator/a" "$TMP/workspace/orchestrator/b"
scope_112_case 34ab4b26 0 'for s in a b; do jq . workspace/orchestrator/$s.json; done'
scope_112_case 34ab4b26 0 'for s in a b; do jq . workspace/orchestrator/$s/state.json; done'
scope_112_case 34ab4b26 0 'for s in a b; do find . -name x; cat workspace/orchestrator/$s.json; done'
scope_112_case 34ab4b26 2 'for s in a b; do . workspace/tmp/x.sh; cat workspace/orchestrator/$s.json; done'
scope_112_case 34ab4b26 2 'for s in a b; do true && . workspace/tmp/x.sh; cat workspace/orchestrator/$s.json; done'
scope_112_case 34ab4b26 2 'for s in a b; do if true; then . workspace/tmp/x.sh; fi; cat workspace/orchestrator/$s.json; done'
scope_112_case 34ab4b26 2 'for s in a b; do command . workspace/tmp/x.sh; cat workspace/orchestrator/$s.json; done'

echo "[119] feedback_aed51c80: markdown table pipes in a data heredoc are not shell pipelines"
install_fixture "indigo"
mkdir -p "$TMP/workspace"
scope_112_case aed51c80 0 "cat > workspace/owner-role-map.md <<'EOF'
| Role | Source |
| --- | --- |
| Owner | companies/otherco/settings/x.md |
EOF"
scope_112_case aed51c80 0 "cat > workspace/owner-role-map.md <<EOF
| Role | Source |
| --- | --- |
| Owner | companies/otherco/settings/x.md |
EOF"
scope_112_case aed51c80 2 "cat > companies/otherco/settings/x.md <<'EOF'
| Role | Source |
EOF"
scope_112_case aed51c80 2 "cat <<'EOF'
cat companies/otherco/settings/x.md
EOF
| bash"
scope_112_case aed51c80 2 "cat <<'EOF'
cat companies/otherco/settings/x.md
EOF
| bash | cat"
scope_112_case aed51c80 2 "cat <<'EOF'
cat companies/otherco/settings/x.md
EOF
| sh | tee x"
scope_112_case aed51c80 2 "cat <<'EOF'
cat companies/otherco/settings/x.md
EOF
|bash|cat"
scope_112_case aed51c80 2 "cat <<'EOF'
cat companies/otherco/settings/x.md
EOF
| Role | Source |"
scope_112_case aed51c80 2 "cat > workspace/owner-role-map.md <<EOF
| Role | Source |
| Owner | \$(cat companies/otherco/settings/x.md) |
EOF"

echo "[120] sweep-2 shell shapes: \$PWD in file:// URLs and --opt= values, plain multi-assignment statements, \$(cat \"\$T\") message values, git commit -m \"\$(cat FILE)\", nested for loops"
install_fixture "indigo"
mkdir -p "$TMP/companies/indigo/projects/site/out" "$TMP/companies/indigo/data/src" \
  "$TMP/companies/indigo/data/final" "$TMP/workspace/tmp" "$TMP/repos/private/app"
touch "$TMP/companies/indigo/projects/site/a.html" "$TMP/companies/otherco/settings/a.md"
# feedback_9028c92c: $PWD leading a file:// URL or a --name= option value is
# the command cwd, like a bare $PWD/ operand.
scope_112_case 9028c92c 0 'chrome --headless --print-to-pdf=companies/indigo/projects/site/a.pdf "file://$PWD/companies/indigo/projects/site/a.html"'
scope_112_case 9028c92c 0 'chrome --headless --print-to-pdf="$PWD/companies/indigo/projects/site/a.pdf" "file://$PWD/companies/indigo/projects/site/a.html"'
scope_112_case 9028c92c 0 'chrome --headless --print-to-pdf=/tmp/a.pdf file://$PWD/workspace/tmp/a.html'
scope_112_case 9028c92c 0 'open "file://${PWD}/companies/indigo/projects/site/a.html"'
scope_112_case 9028c92c 0 'cat ${PWD}/companies/indigo/projects/site/a.html'
scope_112_case 9028c92c 2 'chrome --headless --print-to-pdf=/tmp/a.pdf "file://$PWD/companies/otherco/settings/a.md"'
scope_112_case 9028c92c 2 'chrome --headless --print-to-pdf=$PWD/companies/otherco/settings/a.pdf x'
scope_112_case 9028c92c 2 'open file://$PWD/workspace/../companies/otherco/settings/a.md'
scope_112_case 9028c92c 2 'open "file://$OTHER/workspace/a.html"'
scope_112_case 9028c92c 2 'cat file://$PWDX/workspace/a.html'
# A second cd moves the shell's $PWD somewhere the hook did not follow.
scope_112_case 9028c92c 2 'cd workspace && cd ../companies && cat $PWD/otherco/settings/a.md'
scope_112_case 9028c92c 2 'cd workspace; cd ../companies; open "file://$PWD/otherco/settings/a.md"'
scope_112_case 9028c92c 2 '(cd companies && cat "$PWD/otherco/settings/a.md")'
scope_112_case 9028c92c 0 'cd companies/indigo/projects/site && cat $PWD/a.html'
# feedback_9c861974: a statement of plain assignments sets every variable.
scope_112_case 9c861974 0 'W=companies/indigo/projects/site S=workspace/tmp; cp $S/a.html $W/out/'
scope_112_case 9c861974 0 'W=companies/indigo/projects/site OUT=/tmp/deploy; mkdir -p $OUT && cp -R $W/out/. $OUT/'
scope_112_case 9c861974 0 'A=1 W=companies/indigo/projects/site B=2; find $W -name "*.html" -exec cp {} workspace/tmp/ \;'
scope_112_case 9c861974 2 'W=companies/indigo S=companies/otherco; cp $S/settings/a.md $W/'
scope_112_case 9c861974 2 'S=workspace/tmp W=companies/otherco/settings; cp $W/a.md $S/'
scope_112_case 9c861974 2 'W=companies/indigo S=workspace/tmp cp $S/x $W/'
scope_112_case 9c861974 2 'W=companies/indigo S=$(cat /tmp/p); cp $S/x $W/'
scope_112_case 9c861974 2 'W=companies/indigo S=workspace/tmp S=companies/otherco; cp $S/settings/a.md $W/'
scope_112_case 9c861974 2 'cp $S/a.html $W/out/; W=companies/indigo S=workspace/tmp'
scope_112_case 9c861974 2 'true || W=companies/indigo S=workspace/tmp; cp $S/x $W/'
# feedback_8e7642ef: a quoted variable inside a quoted message substitution.
scope_112_case 8e7642ef 0 'T=$(mktemp /tmp/handoff.XXXXXX); bash core/scripts/handoff-finalize.sh --title t --summary "$(cat "$T")" --slug s'
scope_112_case 8e7642ef 0 'T=$(mktemp); printf x > "$T"; bash core/scripts/handoff-finalize.sh --title t --summary "$(cat $T)" --slug s'
scope_112_case 8e7642ef 0 'T=workspace/tmp/x; bash core/scripts/handoff-finalize.sh --title t --summary "$(cat "$T")" --slug s'
scope_112_case 8e7642ef 2 'bash core/scripts/handoff-finalize.sh --title t --summary "$(cat "$T")" --slug s'
scope_112_case 8e7642ef 2 'T=companies/otherco/settings/a.md; bash core/scripts/handoff-finalize.sh --title t --summary "$(cat "$T")" --slug s'
scope_112_case 8e7642ef 2 'T=$(mktemp -d companies/otherco/x.XXXX); bash core/scripts/handoff-finalize.sh --title t --summary "$(cat "$T")" --slug s'
scope_112_case 8e7642ef 2 'bash core/scripts/handoff-finalize.sh --title t --summary "$(cat "$T")" --slug s; T=$(mktemp)'
# feedback_9b570738: git commit/merge/tag -m takes message text.
scope_112_case 9b570738 0 'git -C repos/private/app commit -m "$(cat /tmp/msg.txt)"'
scope_112_case 9b570738 0 'git commit --message "$(cat workspace/tmp/msg.md)"'
scope_112_case 9b570738 0 'git -C repos/private/app tag -a v1 -m "$(cat /tmp/msg.txt)"'
scope_112_case 9b570738 2 'git commit -m "$(cat companies/otherco/settings/a.md)"'
scope_112_case 9b570738 2 'git commit -m "$(cat $D/msg)"'
scope_112_case 9b570738 2 'git checkout -m "$(cat /tmp/p)"'
scope_112_case 9b570738 2 'git add "$(cat /tmp/p)"'
# feedback_c73294b2: a loop nested directly in another loop's body.
scope_112_case c73294b2 0 'for b in a b; do for ext in png jpg; do cp companies/indigo/data/src/$b.$ext companies/indigo/data/final/$b.$ext; done; done'
scope_112_case c73294b2 2 'for b in a; do for ext in png; do cp companies/indigo/data/src/$b.$ext companies/otherco/settings/$b.$ext; done; done'
scope_112_case c73294b2 2 'for b in a; do for c in otherco; do cp companies/indigo/data/src/$b.png companies/$c/settings/$b.png; done; done'
scope_112_case c73294b2 2 'for b in a; do for ext in ../../../../otherco/settings/x; do cp workspace/tmp/x companies/indigo/data/final/$b/$ext; done; done'
scope_112_case c73294b2 2 'for b in a; do for ext in png; do ext=../../otherco; cp x companies/indigo/$ext/$b; done; done'
scope_112_case c73294b2 2 'for b in a; do while read ext; do cp x companies/indigo/data/final/$b.$ext; done; done'

. "$ROOT/core/scripts/tests/scope-hook-false-blocks.cases.sh"
# Bracketed Next.js dynamic route segment under a repos/ path, and a quoted
# grep regex, are not tenant paths (thread T-20261015 spice-maxx-tokens-948-released).
scope_112_case routeseg 0 'cat repos/private/hq-app/src/app/companies/[slug]/settings/page.tsx'
scope_112_case routeseg 0 'grep -n socket repos/private/hq-app/src/app/companies/[slug]/socket-mode/page.tsx'
scope_112_case routeseg 0 "cat $TMP/repos/private/r/src/app/companies/[slug]/page.tsx"
scope_112_case routeseg 0 'grep -rn "companies/[a-z]+/" repos/private/r'
scope_112_case routeseg 0 "grep -rEn 'companies/[a-z-]+/settings' repos/private/r"
scope_112_case routeseg 2 'cat companies/[a-z]*/settings/x'
scope_112_case routeseg 2 'cat companies/[ow]therco/settings/x'
scope_112_case routeseg 2 'cat repos/../companies/[ow]therco/settings/x'
scope_112_case routeseg 2 'cat workspace/companies/[ow]therco/settings/x'
scope_112_case routeseg 2 'grep -f "companies/[ow]therco/settings/x" repos/private/r'
scope_112_case routeseg 2 'cat "companies/[ow]therco/settings/x"'
# cd into the companies/ root turns later relative words into company
# folders the path scan cannot see (ported from #1436).
scope_112_case cdroot 2 'C=otherco; cd companies; cat "$C/settings/x"'
scope_112_case cdroot 2 'cd companies; cat otherco/settings/x'
scope_112_case cdroot 2 'cd ./companies/ && cat "otherco/settings/x"'
scope_112_case cdroot 2 "cd $TMP/companies; cat otherco/settings/x"
scope_112_case cdroot 2 'pushd companies >/dev/null; cat otherco/settings/x'
scope_112_case cdroot 2 'cd companies/indigo/..; cat otherco/settings/x'
scope_112_case cdroot 2 'D=companies; cd "$D"; cat otherco/settings/x'
scope_112_case cdroot 0 'cd workspace && ls'
scope_112_case cdroot 0 'cd companies/indigo && ls settings'
# Quote-split text piped into a stdin shell hides the path from the scan.
scope_112_case stdinsh 2 "printf '%s' \"cat compa''nies/otherco/settings/x\" | bash"
scope_112_case stdinsh 2 "echo \"cat compa\\\\nies/otherco/settings/x\" | sh"
scope_112_case stdinsh 2 "printf '%s' \"cat compa''nies/otherco/settings/x\" | /bin/bash -s"
scope_112_case stdinsh 2 "printf '%s' 'cat companies/otherco/settings/x' | bash"
scope_112_case stdinsh 0 "printf '%s\\n' 'echo hi' | bash"
scope_112_case stdinsh 0 "printf '%s\\n' hello | cat"

[ "$REGRESSION_FAILURES" -eq 0 ] || fail "$REGRESSION_FAILURES mandatory scope regression cases failed"
echo "PASS: mandatory-scope-authorizer.test.sh"
