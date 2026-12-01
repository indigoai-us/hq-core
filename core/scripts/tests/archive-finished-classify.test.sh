#!/usr/bin/env bash
# /archive-finished closes only child sessions that pass every check. The
# classifier must fail closed: any failed or unknown fact means skip.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
DIR="$ROOT/.claude/skills/archive-finished"
CLASSIFY="$DIR/scripts/classify.sh"
SKILL="$DIR/SKILL.md"
fail() { echo "FAIL: $*" >&2; exit 1; }

[ -f "$SKILL" ] || fail 'archive-finished SKILL.md is missing'
[ -f "$CLASSIFY" ] || fail 'classify.sh is missing'
[ -f "$DIR/agents/openai.yaml" ] || fail 'agents/openai.yaml is missing'

# Skill contract.
fm="$(awk 'NR==1 && $0=="---" {fm=1; next} fm && $0=="---" {exit} fm' "$SKILL")"
printf '%s\n' "$fm" | grep -x >/dev/null 'name: archive-finished' || fail 'skill name is not archive-finished'
for t in mcp__ccd_session_mgmt__list_sessions mcp__ccd_session_mgmt__send_message \
  mcp__ccd_session_mgmt__archive_session mcp__ccd_session_mgmt__list_events; do
  printf '%s\n' "$fm" | grep -F >/dev/null "$t" || fail "allowed-tools lost $t"
done
for s in '--dry-run' 'linked: true' '/handoff-and-archive' 'gh pr view' 'scripts/classify.sh' \
  'HQ-RESUME: /resumework' 'never calls `archive_session` for a' 'HQ-ARCHIVE: archive: yes' 'fresh pass of every check' '--archive-unanswered'; do
  grep -F -- "$s" "$SKILL" >/dev/null || fail "SKILL.md no longer mentions: $s"
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

done_child='{"session_id":"local_a","title":"done","kind":"one_off","report_done":true,
  "prs":[{"repo":"o/r","number":1,"state":"MERGED"},{"repo":"o/r","number":2,"state":"CLOSED"}],
  "open_ask":false,"running":false,"owner_typing":false,"working_children":0}'

run() { printf '%s' "$1" | bash "$CLASSIFY"; }
decision() { run "[$1]" | jq -r '.[0].decision'; }
reasons() { run "[$1]" | jq -r '.[0].reasons | join("|")'; }
with() { printf '%s' "$done_child" | jq -c "$1"; }

# A child that passes every check closes, with no reasons.
[ "$(decision "$done_child")" = close ] || fail 'finished child was not closed'
[ "$(reasons "$done_child")" = "" ] || fail 'closed child carries reasons'
# No PRs at all is fine.
[ "$(decision "$(with '.prs = []')")" = close ] || fail 'child with no PRs was not closed'

expect_skip() { # <jq edit> <reason substring>
  local c out
  c="$(with "$1")"
  [ "$(decision "$c")" = skip ] || fail "expected skip for: $1"
  out="$(reasons "$c")"
  printf '%s' "$out" | grep -F -- "$2" >/dev/null || fail "reason for '$1' was '$out', wanted '$2'"
}

# Each rule-2 test blocks on its own.
expect_skip '.report_done = false' 'report does not say done'
expect_skip '.prs[0].state = "OPEN"' 'PR o/r#1 is still open'
expect_skip '.open_ask = true' 'open ask'
expect_skip '.running = true' 'running a turn'
expect_skip '.owner_typing = true' 'owner is active'
expect_skip '.working_children = 2' 'child sessions still working'

# Protected kinds are never closed.
expect_skip '.kind = "standing"' 'standing lane'
expect_skip '.kind = "conductor"' 'conductor session'
expect_skip '.kind = "owner_opened"' 'opened by the owner'
expect_skip '.kind = "not_child"' 'not started by this session'
expect_skip '.kind = null' 'what kind of session'
expect_skip 'del(.kind)' 'what kind of session'

# Unknown facts fail closed.
expect_skip '.report_done = null' 'could not read its report'
expect_skip 'del(.open_ask)' 'could not check for open asks'
expect_skip '.running = "maybe"' 'whether it is running'
expect_skip 'del(.owner_typing)' 'whether the owner is active'
expect_skip 'del(.prs)' 'could not list its PRs'
expect_skip '.prs = null' 'could not list its PRs'
expect_skip '.prs[0].state = null' 'could not check PR o/r#1'
expect_skip '.prs[0].repo = ""' 'no repo or number'
expect_skip '.prs[0].number = null' 'no repo or number'
expect_skip '.working_children = "x"' 'could not count'
expect_skip 'del(.working_children)' 'could not count'
expect_skip '.working_children = null' 'could not count'
expect_skip '.working_children = false' 'could not count'
expect_skip '.working_children = -1' 'could not count'
expect_skip '.working_children = 0.5' 'could not count'
expect_skip '.prs = ["x"]' 'PR entry is not readable'
expect_skip '.prs[0].number = "abc"' 'no repo or number'
expect_skip '.prs[0].number = 1.5' 'no repo or number'
expect_skip '.prs[0].repo = "norepo"' 'no repo or number'
expect_skip '.report_done = "true"' 'could not read its report'

# Several failures are all reported.
c="$(with '.running = true | .open_ask = true')"
[ "$(run "[$c]" | jq '.[0].reasons | length')" = 2 ] || fail 'not every failed check was reported'

# Order and count are kept across a batch.
batch="[$done_child,$(with '.session_id = "local_b" | .running = true'),$(with '.session_id = "local_c"')]"
[ "$(run "$batch" | jq -r 'map(.session_id + ":" + .decision) | join(",")')" = 'local_a:close,local_b:skip,local_c:close' ] \
  || fail 'batch order or decisions changed'

# --input reads a file.
printf '[%s]' "$done_child" > "$TMP/in.json"
[ "$(bash "$CLASSIFY" --input "$TMP/in.json" | jq -r '.[0].decision')" = close ] || fail '--input did not work'

# Bad input exits 2.
set +e
printf '{}' | bash "$CLASSIFY" >/dev/null 2>&1; [ $? -eq 2 ] || fail 'non-array input did not exit 2'
printf '[{"title":"x"}]' | bash "$CLASSIFY" >/dev/null 2>&1; [ $? -eq 2 ] || fail 'missing session_id did not exit 2'
printf '[{"session_id":"  "}]' | bash "$CLASSIFY" >/dev/null 2>&1; [ $? -eq 2 ] || fail 'blank session_id did not exit 2'
printf '[%s,%s]' "$done_child" "$done_child" | bash "$CLASSIFY" >/dev/null 2>&1; [ $? -eq 2 ] || fail 'duplicate session_id did not exit 2'
printf 'not json' | bash "$CLASSIFY" >/dev/null 2>&1; [ $? -eq 2 ] || fail 'invalid JSON did not exit 2'
bash "$CLASSIFY" --input "$TMP/missing.json" >/dev/null 2>&1; [ $? -eq 2 ] || fail 'missing input file did not exit 2'
bash "$CLASSIFY" --bogus >/dev/null 2>&1; [ $? -eq 2 ] || fail 'unknown argument did not exit 2'
set -e
[ "$(printf '[]' | bash "$CLASSIFY" | jq length)" = 0 ] || fail 'empty input did not give empty output'

echo "PASS: archive-finished classifier"
