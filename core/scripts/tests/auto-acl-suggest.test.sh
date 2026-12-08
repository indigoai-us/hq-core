#!/usr/bin/env bash

# The PostToolUse hook hq-auto-acl-suggest.sh was retired to the native hq-hook
# port in US-062 (hq-cli acl_suggest.rs leaves a request for the HQ daemon); its
# detector cases live with that port. This file keeps the cases for the kept
# state helper core/scripts/share-suggestion-state.sh.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_file() {
  [ -f "$1" ] || fail "missing file: $1"
}

assert_not_file() {
  [ ! -e "$1" ] || fail "unexpected file: $1"
}

assert_empty() {
  local value="$1" label="$2"
  [ -z "$value" ] || fail "$label: expected empty output, got: $value"
}

assert_eq() {
  local actual="$1" expected="$2" label="$3"
  [ "$actual" = "$expected" ] || fail "$label: expected '$expected', got '$actual'"
}

queue_file() {
  local root="$1" session_id="$2" safe
  safe="$(printf '%s' "$session_id" | tr -c 'A-Za-z0-9_-' '_')"
  [ -n "$safe" ] || safe="unknown"
  printf '%s/workspace/orchestrator/share-suggestions/%s.json' "$root" "$safe"
}

write_default_global_prefs() {
  local root="$1"
  mkdir -p "$root/personal/settings"
  cat > "$root/personal/settings/auto-share-preferences.yaml" <<'YAML'
version: 1
defaults:
  enabled: true
artifact_classes:
  deployable: true
  vault_data: true
  checkpoint: false
  handoff: false
surfaces:
  in_session_picker: true
  dm: false
YAML
}

make_root() {
  local name="$1"
  local root="$TMP/$name"
  mkdir -p \
    "$root/.claude/hooks" \
    "$root/core/scripts" \
    "$root/workspace/sessions" \
    "$root/companies/acme/data/reports" \
    "$root/companies/acme/projects/demo/deliverables" \
    "$root/companies/acme/settings" \
    "$root/companies/acme/signals/notes" \
    "$root/companies/acme/sources/meetings" \
    "$root/companies/acme/people/jane-smith"
  cp "$ROOT/core/scripts/share-suggestion-state.sh" "$root/core/scripts/share-suggestion-state.sh"
  chmod +x "$root/core/scripts/share-suggestion-state.sh"
  write_default_global_prefs "$root"
  cat > "$root/companies/acme/people/jane-smith/meta.yaml" <<'YAML'
name: Jane Example
role: Engineering Lead
handles:
  cognito_sub: "person-123"
YAML
  printf '%s' "$root"
}

set_company() {
  local root="$1" session_id="$2" company="$3"
  mkdir -p "$root/workspace/sessions/$session_id"
  cat > "$root/workspace/sessions/$session_id/meta.yaml" <<YAML
session_id: $session_id
company_slug: $company
YAML
}

# The state reader distinguishes an absent pending item from an unreadable one.
HQ_STATE_READ="$(make_root state-read)"
STATE_HELPER="$HQ_STATE_READ/core/scripts/share-suggestion-state.sh"
STATE_FILE="$(queue_file "$HQ_STATE_READ" "state-read")"
state_out="$(CLAUDE_PROJECT_DIR="$HQ_STATE_READ" "$STATE_HELPER" peek state-read)"
assert_empty "$state_out" "missing state file returns the default pending map"

mkdir -p "$(dirname "$STATE_FILE")"
printf '%s\n' '{"company":"acme","artifact":{"path":"companies/acme/reports/normal.md"}}' > "$STATE_FILE"
expected_state='{"artifact":{"path":"companies/acme/reports/normal.md"},"company":"acme"}'
state_out="$(CLAUDE_PROJECT_DIR="$HQ_STATE_READ" "$STATE_HELPER" peek state-read)"
assert_eq "$state_out" "$expected_state" "normal state output remains unchanged"

printf '%s\n' '{not-json' > "$STATE_FILE"
if CLAUDE_PROJECT_DIR="$HQ_STATE_READ" "$STATE_HELPER" peek state-read >"$TMP/state-corrupt.out" 2>"$TMP/state-corrupt.err"; then
  state_status=0
else
  state_status=$?
fi
[ "$state_status" -ne 0 ] || fail "corrupt state file should fail non-zero"
assert_empty "$(cat "$TMP/state-corrupt.out")" "corrupt state file stdout"
assert_eq "$(cat "$TMP/state-corrupt.err")" "share-suggestion-state: unable to read $STATE_FILE (SyntaxError)" "corrupt state diagnostic"

echo "share-suggestion-state reader smoke: ok"
