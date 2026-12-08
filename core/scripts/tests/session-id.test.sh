#!/usr/bin/env bash
# hq-core: public
# Unit tests for core/scripts/lib/session-id.sh
#
# The resolver decides which session every per-session artifact is written to,
# so its precedence and its validation are both load-bearing:
#
#   - Precedence: the session environment describes the process actually
#     running; workspace/sessions/.current is one global pointer that every hook
#     event rewrites, so it is the last resort, not the first.
#   - Validation: the id becomes a path segment under workspace/sessions/, so a
#     traversal- or separator-shaped value must never be returned.

set -euo pipefail

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/session-id.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
assert_eq() { [ "$1" = "$2" ] || fail "$3: expected '$2', got '$1'"; }

# The test process may itself carry a session id; start from a clean slate.
unset HQ_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID \
      CODEX_SESSION_ID CODEX_THREAD_ID GROK_SESSION_ID \
      ANTIGRAVITY_CONVERSATION_ID HQ_FLEET_SESSION_ID || true

# shellcheck source=../lib/session-id.sh
. "$LIB"

mkdir -p "$TMP/workspace/sessions"

echo "[1] validation accepts ordinary ids and rejects path-shaped ones"
for good in abc sess-1 08f64a43-b69b-4105-90bd-1ff2fd989f85 run.2026_08 A1; do
  session_id_is_valid "$good" || fail "should accept '$good'"
done
for bad in "" "." ".." "../escape" "a/b" 'a b' 'a$b' 'a;b' '/abs' 'a\b'; do
  if session_id_is_valid "$bad"; then
    fail "should reject '$bad'"
  fi
done

echo "[2] no env and no .current resolves to empty"
assert_eq "$(session_id_resolve "$TMP")" "" "empty resolution"

echo "[3] .current is used when the environment is silent"
printf 'from-current\n' > "$TMP/workspace/sessions/.current"
assert_eq "$(session_id_resolve "$TMP")" "from-current" ".current fallback"

echo "[4] every supported env var beats .current"
for var in HQ_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID \
           CODEX_SESSION_ID CODEX_THREAD_ID GROK_SESSION_ID \
           ANTIGRAVITY_CONVERSATION_ID HQ_FLEET_SESSION_ID; do
  got="$(env "$var=from-$var" bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
  assert_eq "$got" "from-$var" "$var must beat .current"
done

echo "[5] precedence runs HQ_SESSION_ID -> Claude -> Codex -> Grok -> Antigravity -> Fleet, first wins"
got="$(env HQ_SESSION_ID=a CLAUDE_CODE_SESSION_ID=b CLAUDE_SESSION_ID=c \
        CODEX_SESSION_ID=d CODEX_THREAD_ID=e GROK_SESSION_ID=g ANTIGRAVITY_CONVERSATION_ID=ag \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "a" "HQ_SESSION_ID outranks all"
got="$(env CLAUDE_CODE_SESSION_ID=b CLAUDE_SESSION_ID=c CODEX_SESSION_ID=d \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "b" "CLAUDE_CODE_SESSION_ID outranks CLAUDE_SESSION_ID and Codex"
got="$(env CLAUDE_SESSION_ID=c CODEX_SESSION_ID=d CODEX_THREAD_ID=e \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "c" "CLAUDE_SESSION_ID outranks Codex"
got="$(env CODEX_SESSION_ID=d CODEX_THREAD_ID=e GROK_SESSION_ID=g \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "d" "CODEX_SESSION_ID outranks CODEX_THREAD_ID and Grok"
got="$(env CODEX_THREAD_ID=e GROK_SESSION_ID=g \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "e" "CODEX_THREAD_ID outranks Grok"
got="$(env GROK_SESSION_ID=g ANTIGRAVITY_CONVERSATION_ID=ag \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "g" "GROK_SESSION_ID outranks Antigravity"
got="$(env ANTIGRAVITY_CONVERSATION_ID=ag HQ_FLEET_SESSION_ID=fleet-1 \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "ag" "ANTIGRAVITY_CONVERSATION_ID outranks Fleet"
got="$(env ANTIGRAVITY_CONVERSATION_ID=ag \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "ag" "ANTIGRAVITY_CONVERSATION_ID beats .current"

echo "[6] a malformed or empty env value is skipped, not fatal"
got="$(env HQ_SESSION_ID=../escape CLAUDE_CODE_SESSION_ID=good-one \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "good-one" "malformed high-precedence value falls through"
got="$(env HQ_SESSION_ID= CLAUDE_CODE_SESSION_ID=good-one \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "good-one" "empty high-precedence value falls through"
got="$(env HQ_SESSION_ID=../escape \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "from-current" "malformed env falls all the way to .current"

echo "[7] surrounding whitespace is tolerated in both sources"
got="$(env CLAUDE_CODE_SESSION_ID='  padded-id  ' \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "padded-id" "env value is trimmed"
printf '  padded-current  \n' > "$TMP/workspace/sessions/.current"
assert_eq "$(session_id_resolve "$TMP")" "padded-current" ".current value is trimmed"

echo "[8] a malformed .current yields empty rather than a traversal"
printf '../escape\n' > "$TMP/workspace/sessions/.current"
assert_eq "$(session_id_resolve "$TMP")" "" "malformed .current rejected"

echo "[9] a missing root is not fatal"
assert_eq "$(session_id_resolve "$TMP/nope")" "" "missing root resolves empty"
assert_eq "$(session_id_resolve "")" "" "empty root resolves empty"

echo "[10] HQ_FLEET_SESSION_ID (HQ Fleet runtime scheduled jobs) is a source"
printf 'from-current\n' > "$TMP/workspace/sessions/.current"
got="$(env HQ_FLEET_SESSION_ID=fleet-job-1 \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "fleet-job-1" "HQ_FLEET_SESSION_ID alone beats .current"
got="$(env HQ_SESSION_ID=a CLAUDE_CODE_SESSION_ID=b GROK_SESSION_ID=g HQ_FLEET_SESSION_ID=fleet-job-1 \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "a" "explicit and runtime ids outrank the fleet id"
got="$(env GROK_SESSION_ID=g HQ_FLEET_SESSION_ID=fleet-job-1 \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "g" "runtime ids outrank the fleet id"
got="$(env HQ_FLEET_SESSION_ID=../escape \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "from-current" "malformed fleet id is rejected"
got="$(env HQ_FLEET_SESSION_ID='  fleet-pad  ' \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "fleet-pad" "fleet id is trimmed"

echo "[cursor resolver] Shared CURSOR_TRACE_ID is never an identity"
# Cursor exports CURSOR_AGENT=1 and a per-window CURSOR_TRACE_ID that every chat
# in the window shares, and no conversation id. Resolving either would bind two
# concurrent chats to one session record.
printf 'from-current\n' > "$TMP/workspace/sessions/.current"
got="$(env -u CURSOR_AGENT -u CURSOR_TRACE_ID CURSOR_AGENT=1 CURSOR_TRACE_ID=trace-shared \
        bash -c '. "$1"; session_id_from_env' _ "$LIB")"
assert_eq "$got" "" "Cursor marker variables are not a session id"
got="$(env CURSOR_AGENT=1 CURSOR_TRACE_ID=trace-shared \
        bash -c '. "$1"; session_id_resolve "$2"' _ "$LIB" "$TMP")"
assert_eq "$got" "from-current" "Cursor markers do not outrank .current"

echo "[payload] hook payloads name the session through session_id or Cursor's conversation_id"
# Cursor sends conversation_id on every hook and session_id only on sessionStart.
command -v session_id_from_payload >/dev/null 2>&1 || fail "session_id_from_payload is not defined"
assert_eq "$(session_id_from_payload '{"conversation_id":"c7f1-chat","cursor_version":"2.0.1","hook_event_name":"preToolUse"}')" \
  "c7f1-chat" "conversation_id-only payload"
assert_eq "$(session_id_from_payload '{"conversationId":"camel-chat"}')" "camel-chat" "conversationId payload"
assert_eq "$(session_id_from_payload '{"session_id":"sess-a","conversation_id":"conv-b"}')" "sess-a" "session_id outranks conversation_id"
assert_eq "$(session_id_from_payload '{"tool_input":{"session_id":"nested"},"cursor_version":"2"}')" "" "nested key never counts"
assert_eq "$(session_id_from_payload '{"conversation_id":"../escape"}')" "" "path-shaped conversation_id rejected"
assert_eq "$(session_id_from_payload '{"session_id":"../escape","conversation_id":"ok-1"}')" "" "malformed session_id is not skipped for the next key"
assert_eq "$(session_id_from_payload '')" "" "empty payload"
# The bash fallback (no jq on PATH) reads the same keys.
nojq_bin="$TMP/nojq-bin"
mkdir -p "$nojq_bin"
for tool in bash tr; do ln -s "$(command -v "$tool")" "$nojq_bin/$tool"; done
got="$(PATH="$nojq_bin" bash -c '. "$1"; session_id_from_payload "{\"conversation_id\": \"nojq-chat\", \"cursor_version\": \"2\"}"' _ "$LIB")"
assert_eq "$got" "nojq-chat" "conversation_id without jq"

SRC_SCRIPTS="$(cd "$(dirname "$LIB")/.." && pwd)"
. "$(dirname "${BASH_SOURCE[0]}")/lib/session-native-prerequisite.sh"
session_native_available "$SRC_SCRIPTS/lib/hq-cli-floor.sh" "session-id" || exit 0

echo "[11] hq-session.sh binds a company with only HQ_FLEET_SESSION_ID set"
FR="$TMP/fleetroot"
mkdir -p "$FR/core/scripts/lib" "$FR/.codex/hooks" "$FR/workspace/sessions" \
         "$FR/companies/indigo" "$FR/home"
cp "$SRC_SCRIPTS/hq-session.sh" "$FR/core/scripts/hq-session.sh"
cp "$SRC_SCRIPTS/lib/hq-cli-floor.sh" "$FR/core/scripts/lib/"
printf 'version: 1\n' > "$FR/core/core.yaml"
printf 'companies:\n  indigo:\n    name: Indigo\n  beta:\n    name: Beta\n' > "$FR/companies/manifest.yaml"
cp "$SRC_SCRIPTS/lib/session-scope-capability.sh" "$SRC_SCRIPTS/lib/session-id.sh" "$FR/core/scripts/lib/"
cp "$SRC_SCRIPTS/hqd-hook-flag-cache-lib.sh" "$FR/core/scripts/"
mkdir -p "$FR/core/scripts" && cp "$SRC_SCRIPTS/../../core/scripts/setup-path-flag.cjs" "$FR/core/scripts/"
chmod +x "$FR/core/scripts/hq-session.sh"
fleet_hs() {
  env -u HQ_ROOT -u CLAUDE_PROJECT_DIR HOME="$FR/home" \
      HQ_FLEET_SESSION_ID=fleet-job-1 "$FR/core/scripts/hq-session.sh" "$@"
}
fleet_hs set company_slug indigo >/dev/null 2>"$TMP/fleet.err" \
  || fail "set company_slug failed with only HQ_FLEET_SESSION_ID: $(cat "$TMP/fleet.err")"
assert_eq "$(fleet_hs get company_slug)" "indigo" "company bound to the fleet session"
[ -d "$FR/workspace/sessions/fleet-job-1" ] || fail "session record not keyed by fleet id"

echo "[12] Cursor: the write error names the Cursor fix"
cursor_hs() {
  env -u HQ_ROOT -u CLAUDE_PROJECT_DIR -u HQ_FLEET_SESSION_ID -u CURSOR_AGENT -u CURSOR_TRACE_ID \
      HOME="$FR/home" "$@"
}
if cursor_hs CURSOR_AGENT=1 CURSOR_TRACE_ID=trace-shared \
     "$FR/core/scripts/hq-session.sh" set company_slug indigo >/dev/null 2>"$TMP/cursor.err"; then
  fail "Cursor write with no session id must fail"
fi
grep -q 'Cursor does not export a session id' "$TMP/cursor.err" \
  || fail "Cursor write error lacks the Cursor hint: $(cat "$TMP/cursor.err")"
grep -q 'export HQ_SESSION_ID=<id>' "$TMP/cursor.err" \
  || fail "Cursor hint does not name HQ_SESSION_ID: $(cat "$TMP/cursor.err")"
[ ! -e "$FR/workspace/sessions/trace-shared" ] || fail "CURSOR_TRACE_ID was used as a session id"
if cursor_hs CURSOR_TRACE_ID=trace-shared \
     "$FR/core/scripts/hq-session.sh" set company_slug indigo >/dev/null 2>"$TMP/cursor-term.err"; then
  fail "Cursor terminal write with no session id must fail"
fi
grep -q 'Cursor does not export a session id' "$TMP/cursor-term.err" \
  || fail "Cursor terminal write error lacks the Cursor hint"
if cursor_hs "$FR/core/scripts/hq-session.sh" set company_slug indigo >/dev/null 2>"$TMP/plain.err"; then
  fail "write with no session id must fail outside Cursor"
fi
if grep -q 'Cursor' "$TMP/plain.err"; then
  fail "Cursor hint printed outside Cursor: $(cat "$TMP/plain.err")"
fi
cursor_hs CURSOR_AGENT=1 CURSOR_TRACE_ID=trace-shared HQ_SESSION_ID=cursor-chat-1 \
    "$FR/core/scripts/hq-session.sh" set company_slug indigo >/dev/null 2>"$TMP/cursor-ok.err" \
  || fail "Cursor write with HQ_SESSION_ID failed: $(cat "$TMP/cursor-ok.err")"
[ -d "$FR/workspace/sessions/cursor-chat-1" ] || fail "Cursor session record not keyed by HQ_SESSION_ID"
cursor_hs CURSOR_AGENT=1 "$FR/core/scripts/hq-session.sh" --session-id cursor-chat-2 \
    set company_slug indigo >/dev/null 2>"$TMP/cursor-flag.err" \
  || fail "Cursor write with --session-id failed: $(cat "$TMP/cursor-flag.err")"
[ -d "$FR/workspace/sessions/cursor-chat-2" ] || fail "Cursor session record not keyed by --session-id"

echo "[13] Antigravity: ANTIGRAVITY_CONVERSATION_ID resolves current/set/add/remove without touching .current"
mkdir -p "$FR/companies/beta" "$FR/workspace/sessions/foreign-current"
printf 'foreign-current\n' > "$FR/workspace/sessions/.current"
printf 'session_id: foreign-current\ncompany_slug: beta\nsenior: user\n' > "$FR/workspace/sessions/foreign-current/meta.yaml"
cp "$FR/workspace/sessions/foreign-current/meta.yaml" "$TMP/foreign-before"
mkdir -p "$FR/core/settings"
printf 'hooks:\n  multi-company-session-lock: true\n' > "$FR/core/settings/hooks.yaml"
ag_hs() {
  env -u HQ_ROOT -u CLAUDE_PROJECT_DIR -u HQ_FLEET_SESSION_ID \
      -u CURSOR_AGENT -u CURSOR_TRACE_ID -u __CFBundleIdentifier \
      -u ANTIGRAVITY_CONVERSATION_ID \
      HOME="$FR/home" "$@"
}
assert_eq "$(ag_hs ANTIGRAVITY_CONVERSATION_ID=ag-conv-1 "$FR/core/scripts/hq-session.sh" current)" \
  "ag-conv-1" "hq-session.sh current uses ANTIGRAVITY_CONVERSATION_ID over .current"
ag_hs __CFBundleIdentifier=com.google.antigravity ANTIGRAVITY_CONVERSATION_ID=ag-conv-1 \
    "$FR/core/scripts/hq-session.sh" set company_slug indigo >/dev/null 2>"$TMP/ag-set.err" \
  || fail "Antigravity set company_slug failed: $(cat "$TMP/ag-set.err")"
if grep -q 'is unset or invalid' "$TMP/ag-set.err"; then
  fail "Antigravity fallback hint printed when ANTIGRAVITY_CONVERSATION_ID was valid: $(cat "$TMP/ag-set.err")"
fi
assert_eq "$(ag_hs ANTIGRAVITY_CONVERSATION_ID=ag-conv-1 "$FR/core/scripts/hq-session.sh" get company_slug)" \
  "indigo" "Antigravity session bound to indigo"
ag_hs __CFBundleIdentifier=com.google.antigravity ANTIGRAVITY_CONVERSATION_ID=ag-conv-1 \
    "$FR/core/scripts/hq-session.sh" add company beta >/dev/null 2>"$TMP/ag-add.err" \
  || fail "Antigravity add company failed: $(cat "$TMP/ag-add.err")"
assert_eq "$(ag_hs ANTIGRAVITY_CONVERSATION_ID=ag-conv-1 "$FR/core/scripts/hq-session.sh" get company_slugs)" \
  "indigo,beta" "Antigravity add company updated lock set"
ag_hs __CFBundleIdentifier=com.google.antigravity ANTIGRAVITY_CONVERSATION_ID=ag-conv-1 \
    "$FR/core/scripts/hq-session.sh" remove company beta >/dev/null 2>"$TMP/ag-rm.err" \
  || fail "Antigravity remove company failed: $(cat "$TMP/ag-rm.err")"
assert_eq "$(ag_hs ANTIGRAVITY_CONVERSATION_ID=ag-conv-1 "$FR/core/scripts/hq-session.sh" get company_slugs)" \
  "indigo" "Antigravity remove company updated lock set"
cmp "$TMP/foreign-before" "$FR/workspace/sessions/foreign-current/meta.yaml" \
  || fail "Antigravity writes mutated .current session"
if ag_hs __CFBundleIdentifier=com.google.antigravity \
     "$FR/core/scripts/hq-session.sh" set company_slug indigo >/dev/null 2>"$TMP/ag-unset.err"; then
  fail "Antigravity write without ANTIGRAVITY_CONVERSATION_ID must fail"
fi
grep -q 'ANTIGRAVITY_CONVERSATION_ID is unset or invalid' "$TMP/ag-unset.err" \
  || fail "Antigravity unset hint missing ANTIGRAVITY_CONVERSATION_ID: $(cat "$TMP/ag-unset.err")"
if ag_hs __CFBundleIdentifier=com.google.antigravity ANTIGRAVITY_CONVERSATION_ID=../escape \
     "$FR/core/scripts/hq-session.sh" set company_slug indigo >/dev/null 2>"$TMP/ag-bad.err"; then
  fail "Antigravity write with invalid ANTIGRAVITY_CONVERSATION_ID must fail"
fi
grep -q 'ANTIGRAVITY_CONVERSATION_ID is unset or invalid' "$TMP/ag-bad.err" \
  || fail "Antigravity invalid hint missing ANTIGRAVITY_CONVERSATION_ID: $(cat "$TMP/ag-bad.err")"

echo "[14] journal.sh keys active journal pointer by ANTIGRAVITY_CONVERSATION_ID"
JOURNAL_HELPER="$SRC_SCRIPTS/../../.claude/skills/_shared/journal.sh"
if [ -x "$JOURNAL_HELPER" ]; then
  JR="$TMP/journalroot"
  mkdir -p "$JR/.claude/state" "$JR/companies/indigo/projects/demo"
  JR="$(cd "$JR" && pwd -P)"
  ag_jpath="$(env -u HQ_JOURNAL_SESSION -u HQ_SESSION_ID -u CLAUDE_CODE_SESSION_ID \
    -u CLAUDE_SESSION_ID -u CODEX_SESSION_ID -u CODEX_THREAD_ID -u GROK_SESSION_ID \
    -u HQ_FLEET_SESSION_ID ANTIGRAVITY_CONVERSATION_ID=ag-journal-conv-1 \
    CLAUDE_PROJECT_DIR="$JR" "$JOURNAL_HELPER" open brainstorm "$JR/companies/indigo/projects/demo" ag-thr)"
  [ -f "$ag_jpath" ] || fail "journal.sh open failed under ANTIGRAVITY_CONVERSATION_ID"
  assert_eq "$(env -u HQ_JOURNAL_SESSION -u HQ_SESSION_ID -u CLAUDE_CODE_SESSION_ID \
    -u CLAUDE_SESSION_ID -u CODEX_SESSION_ID -u CODEX_THREAD_ID -u GROK_SESSION_ID \
    -u HQ_FLEET_SESSION_ID ANTIGRAVITY_CONVERSATION_ID=ag-journal-conv-1 \
    CLAUDE_PROJECT_DIR="$JR" "$JOURNAL_HELPER" path)" "$ag_jpath" "journal.sh path resolves via ANTIGRAVITY_CONVERSATION_ID"
  ag_ptr="$(grep -rlF "$ag_jpath" "$JR/.claude/state/active-journal.d" | head -1)"
  [ -n "$ag_ptr" ] || fail "journal.sh did not write scoped pointer under active-journal.d"
  case "$(basename "$ag_ptr")" in
    ag-journal-conv-1-*) ;;
    *) fail "journal.sh pointer not keyed by ANTIGRAVITY_CONVERSATION_ID: $ag_ptr" ;;
  esac
fi

echo "PASS: session-id.test.sh"
