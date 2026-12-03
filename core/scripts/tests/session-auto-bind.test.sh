#!/usr/bin/env bash
# hq-core: public
# session-auto-bind + Grok SessionStart inherit + authorizer re-read.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
TMP="$(cd "$TMP" && pwd -P)"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "  PASS: $*"; }

mkdir -p "$TMP/.claude/hooks" "$TMP/core/scripts/lib" "$TMP/bin" \
  "$TMP/companies/indigo/settings" "$TMP/companies/otherco/settings" \
  "$TMP/companies/cmp_FIXTURE/settings" \
  "$TMP/workspace/sessions/parent-sid" "$TMP/workspace/sessions/child-sid" \
  "$TMP/.grok/hooks"

cp "$ROOT/.claude/hooks/mandatory-scope-authorizer.sh" "$TMP/.claude/hooks/"
cp "$ROOT/.claude/hooks/bash-arith-subst-guard-lib.sh" "$ROOT/.claude/hooks/path-fold-lib.sh" "$TMP/.claude/hooks/"
cp "$ROOT/.claude/hooks/hook-gate.sh" "$TMP/.claude/hooks/" 2>/dev/null || true
cp "$ROOT/core/scripts/lib/session-authz.sh" "$TMP/core/scripts/lib/"
cp "$ROOT/core/scripts/lib/session-scope-capability.sh" "$TMP/core/scripts/lib/"
cp "$ROOT/core/scripts/lib/session-id.sh" "$TMP/core/scripts/lib/"
cp "$ROOT/core/scripts/lib/session-auto-bind.sh" "$TMP/core/scripts/lib/"
cp "$ROOT/core/scripts/tests/fixtures/us027-retired/.grok/hooks/hq-grok-hook-adapter.sh" "$TMP/.grok/hooks/"
chmod +x "$TMP/.claude/hooks/mandatory-scope-authorizer.sh" "$TMP/.grok/hooks/hq-grok-hook-adapter.sh"
touch "$TMP/companies/indigo/settings/foo.yaml"
touch "$TMP/companies/cmp_FIXTURE/settings/foo.yaml"
printf 'companies:\n  indigo:\n    name: Indigo\n  otherco:\n    name: otherco\n' \
  > "$TMP/companies/manifest.yaml"

cat > "$TMP/bin/hq" <<'HQ'
#!/usr/bin/env bash
if [ "$1" = "mesh" ] && [ "$2" = "context" ] && [ "$3" = "default" ] && [ "$4" = "get" ] && [ "$5" = "--json" ]; then
  if [ "${HQ_SLOW_DEFAULT:-}" = "1" ]; then
    sleep 5
  fi
  printf '%s\n' "${HQ_DEFAULT_COMPANY_JSON:-}"
fi
HQ
chmod +x "$TMP/bin/hq"
PATH="$TMP/bin:$PATH"

# shellcheck source=../lib/session-scope-capability.sh
. "$TMP/core/scripts/lib/session-scope-capability.sh"
# shellcheck source=../lib/session-auto-bind.sh
. "$TMP/core/scripts/lib/session-auto-bind.sh"

TR_REAL="$(command -v tr)"
mkdir -p "$TMP/tr-count-bin"
cat > "$TMP/tr-count-bin/tr" <<'TR'
#!/bin/sh
printf 'called\n' >> "$TR_CALLS_FILE"
exec "$TR_REAL" "$@"
TR
chmod +x "$TMP/tr-count-bin/tr"

run_auth() {
  local payload="$1"
  local rc=0
  : > "$TMP/err.txt"
  printf '%s' "$payload" | HQ_ROOT="$TMP" CLAUDE_PROJECT_DIR="$TMP" \
    bash "$TMP/.claude/hooks/mandatory-scope-authorizer.sh" 2>"$TMP/err.txt" || rc=$?
  printf '%s' "$rc"
}

echo "== spawn env binds an unbound sid =="
unset HQ_SPAWN_COMPANY HQ_PARENT_SESSION_ID || true
session_auto_bind_apply "$TMP" "child-sid"
[ -z "$(session_auto_bind_meta_slug "$TMP" "child-sid")" ] \
  || fail "unbound sid must stay unbound without a safe source"

HQ_SPAWN_COMPANY=indigo session_auto_bind_apply "$TMP" "child-sid"
[ "$(session_auto_bind_meta_slug "$TMP" "child-sid")" = "indigo" ] \
  || fail "HQ_SPAWN_COMPANY did not bind indigo"
[ "$(session_scope_read "$TMP" "child-sid")" = "indigo" ] \
  || fail "capability not minted"

payload='{"tool_name":"Read","session_id":"child-sid","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
rc="$(run_auth "$payload")"
[ "$rc" = "0" ] || fail "Read companies/indigo after spawn bind should allow, got $rc"
pass "unbound sid + HQ_SPAWN_COMPANY=indigo allows indigo Read"

echo "== spawn env binds a case-sensitive cloud company ID =="
HQ_SPAWN_COMPANY=cmp_FIXTURE session_auto_bind_apply "$TMP" "opaque-child"
[ "$(session_auto_bind_meta_slug "$TMP" "opaque-child")" = "cmp_FIXTURE" ] \
  || fail "HQ_SPAWN_COMPANY did not bind the case-sensitive company ID"
[ "$(session_scope_read "$TMP" "opaque-child")" = "cmp_FIXTURE" ] \
  || fail "case-sensitive company ID capability not minted"
payload='{"tool_name":"Read","session_id":"opaque-child","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/cmp_FIXTURE/settings/foo.yaml"}}'
rc="$(run_auth "$payload")"
[ "$rc" = "0" ] || fail "Read exact case-sensitive company after spawn bind should allow, got $rc"
pass "spawn bind carries the exact company ID through capability and scope authorizer"

echo "== auto-bind requires the exact real company directory entry =="
mkdir -p "$TMP/companies/Acme"
ln -s Acme "$TMP/companies/acme"
HQ_SPAWN_COMPANY=Acme session_auto_bind_apply "$TMP" "exact-case-company"
[ "$(session_auto_bind_meta_slug "$TMP" "exact-case-company")" = "Acme" ] \
  || fail "exact directory name did not bind Acme"
[ "$(session_scope_read "$TMP" "exact-case-company")" = "Acme" ] \
  || fail "exact directory name did not mint the Acme capability"
pass "exact real directory name binds and mints the matching capability"

echo "== exact existing bindings do not case-fold on SessionStart =="
for sid in exact-bound-apply exact-bound-default; do
  mkdir -p "$TMP/workspace/sessions/$sid"
  printf 'session_id: %s\ncompany_slug: indigo\ncompany_source: session\n' "$sid" \
    > "$TMP/workspace/sessions/$sid/meta.yaml"
  session_scope_mint "$TMP" "$sid" "indigo"
done
: > "$TMP/tr-calls"
PATH="$TMP/tr-count-bin:$PATH" TR_CALLS_FILE="$TMP/tr-calls" TR_REAL="$TR_REAL" \
  session_auto_bind_apply "$TMP" "exact-bound-apply"
[ ! -s "$TMP/tr-calls" ] \
  || fail "exact bound SessionStart invoked tr"
: > "$TMP/tr-calls"
PATH="$TMP/tr-count-bin:$PATH" TR_CALLS_FILE="$TMP/tr-calls" TR_REAL="$TR_REAL" \
  session_auto_bind_apply_validated_default "$TMP" "exact-bound-default" "indigo" "cmp_indigo" 0 false
[ ! -s "$TMP/tr-calls" ] \
  || fail "exact validated binding invoked tr"
pass "exact scope and metadata slugs take the builtin-only path in both apply functions"

HQ_SPAWN_COMPANY=acme HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 \
  session_auto_bind_apply "$TMP" "case-alias-company"
[ ! -f "$TMP/workspace/sessions/case-alias-company/meta.yaml" ] \
  || fail "symlink alias acme bound when only real directory Acme exists"
[ -z "$(session_scope_read "$TMP" "case-alias-company")" ] \
  || fail "symlink alias minted a company capability"
pass "symlinked case alias is refused"

echo "== stale case aliases cannot survive an auto-bind decision =="
mkdir -p "$TMP/workspace/sessions/stale-alias-fallback"
printf 'session_id: stale-alias-fallback\ncompany_slug: acme\ncompany_source: session\n' \
  > "$TMP/workspace/sessions/stale-alias-fallback/meta.yaml"
session_scope_mint "$TMP" "stale-alias-fallback" "acme"
unset HQ_PARENT_SESSION_ID
HQ_SPAWN_COMPANY=Acme session_auto_bind_apply "$TMP" "stale-alias-fallback"
[ "$(session_auto_bind_meta_slug "$TMP" "stale-alias-fallback")" = "Acme" ] \
  || fail "trusted exact fallback left stale alias in session metadata"
grep -qx 'company_source: spawn' "$TMP/workspace/sessions/stale-alias-fallback/meta.yaml" \
  || fail "trusted exact fallback did not record the replacement source"
[ "$(session_scope_read "$TMP" "stale-alias-fallback")" = "Acme" ] \
  || fail "trusted exact fallback left the stale alias capability"
pass "trusted exact fallback repairs stale metadata and capability"

mkdir -p "$TMP/workspace/sessions/stale-alias-unbound"
printf 'session_id: stale-alias-unbound\ncompany_slug: acme\ncompany_source: session\n' \
  > "$TMP/workspace/sessions/stale-alias-unbound/meta.yaml"
session_scope_mint "$TMP" "stale-alias-unbound" "acme"
unset HQ_SPAWN_COMPANY HQ_PARENT_SESSION_ID
HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 \
  session_auto_bind_apply "$TMP" "stale-alias-unbound"
[ -z "$(session_auto_bind_meta_slug "$TMP" "stale-alias-unbound")" ] \
  || fail "stale alias remained in metadata without a valid replacement"
[ ! -e "$TMP/workspace/sessions/stale-alias-unbound/scope-capability.json" ] \
  || fail "stale alias capability remained without a valid replacement"
pass "stale alias and capability are cleared when no replacement exists"

echo "== parent inherit, never cwd guess =="
rm -rf "$TMP/workspace/sessions/child-sid"
mkdir -p "$TMP/workspace/sessions/child-sid"
printf 'session_id: parent-sid\ncompany_slug: indigo\n' > "$TMP/workspace/sessions/parent-sid/meta.yaml"
session_scope_mint "$TMP" "parent-sid" "indigo"

unset HQ_SPAWN_COMPANY
session_auto_bind_apply "$TMP" "child-sid"
[ -z "$(session_auto_bind_meta_slug "$TMP" "child-sid")" ] \
  || fail "cwd/companies fragments must not invent a tenant"

HQ_PARENT_SESSION_ID=parent-sid session_auto_bind_apply "$TMP" "child-sid"
[ "$(session_auto_bind_meta_slug "$TMP" "child-sid")" = "indigo" ] \
  || fail "child did not inherit parent indigo"
pass "child inherits parent company_slug"

# DEV-4034 (c): the parent id is a path segment. A path-like id or a
# symlinked parent folder never supplies a company, and a refused parent
# never creates the child's folder through a parent-sourced bind.
mkdir -p "$TMP/elsewhere/sessions/evil"
printf 'session_id: evil\ncompany_slug: otherco\n' > "$TMP/elsewhere/sessions/evil/meta.yaml"
ln -s "$TMP/elsewhere/sessions/evil" "$TMP/workspace/sessions/parent-link"
mkdir -p "$TMP/workspace/sessions/parent-metalink"
ln -s "$TMP/elsewhere/sessions/evil/meta.yaml" "$TMP/workspace/sessions/parent-metalink/meta.yaml"
for bad_parent in '../../elsewhere/sessions/evil' 'a/b' '..' 'parent-link' 'parent-metalink'; do
  rm -rf "$TMP/workspace/sessions/child-bad"
  HQ_PARENT_SESSION_ID="$bad_parent" session_auto_bind_apply "$TMP" "child-bad"
  [ -z "$(session_auto_bind_meta_slug "$TMP" "child-bad")" ] \
    || fail "parent id '$bad_parent' bound a company"
  [ ! -e "$TMP/workspace/sessions/child-bad" ] \
    || fail "parent id '$bad_parent' created the child folder"
done
[ "$(session_auto_bind_resolve "$TMP" "child-bad" "../../elsewhere/sessions/evil")" = "" ] \
  || fail "explicit path-like parent argument resolved a company"
rm -rf "$TMP/workspace/sessions/parent-link" "$TMP/workspace/sessions/parent-metalink" "$TMP/elsewhere"
pass "path-like or symlinked parent ids bind nothing"

echo "== device default binds only when unbound =="
unset HQ_SPAWN_COMPANY HQ_PARENT_SESSION_ID HQ_AGENT_WORKDIR HQ_AGENT_COMPANY_DIR HQ_AGENT_IDENTITY_FILE HQ_AGENT_ROOT_PREFIX || true
rm -rf "$TMP/workspace/sessions/child-sid"
HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"indigo","enabled":true,"needsChoice":false,"source":"configured"}' \
  session_auto_bind_apply "$TMP" "child-sid"
[ "$(session_auto_bind_meta_slug "$TMP" "child-sid")" = "indigo" ] \
  || fail "enabled device default did not bind indigo"
grep -qx 'company_source: device_default' "$TMP/workspace/sessions/child-sid/meta.yaml" \
  || fail "device-default source missing from meta.yaml"
grep -qx 'senior: user' "$TMP/workspace/sessions/child-sid/meta.yaml" \
  || fail "device-default bootstrap missing senior: user"
pass "unbound session binds the enabled device default with its source"

printf 'session_id: child-sid\ncompany_slug: otherco\ncompany_source: session\n' \
  > "$TMP/workspace/sessions/child-sid/meta.yaml"
HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"indigo","enabled":true,"needsChoice":false,"source":"configured"}' \
  session_auto_bind_apply "$TMP" "child-sid"
[ "$(session_auto_bind_meta_slug "$TMP" "child-sid")" = "otherco" ] \
  || fail "existing session company was overwritten by device default"
pass "existing session company beats the device default"

mkdir -p "$TMP/work-context/sessions"
printf '{"sessionId":"held-sid","contextStatus":"needs_company"}\n' \
  > "$TMP/work-context/sessions/held-sid.json"
rm -rf "$TMP/workspace/sessions/held-sid"
HQ_WORK_CONTEXT_ROOT="$TMP/work-context" \
  HQ_DEFAULT_COMPANY_JSON='{"defaultCompany":{"slug":"indigo","enabled":true,"repairHeldWithDefault":false}}' \
  session_auto_bind_apply "$TMP" "held-sid"
[ ! -f "$TMP/workspace/sessions/held-sid/meta.yaml" ] \
  || fail "held session was repaired without repairHeldWithDefault opt-in"
pass "held unbound session ignores non-opt-in default repair"

HQ_WORK_CONTEXT_ROOT="$TMP/work-context" \
  HQ_DEFAULT_COMPANY_JSON='{"defaultCompany":{"slug":"indigo","enabled":true,"repairHeldWithDefault":true}}' \
  session_auto_bind_apply "$TMP" "held-sid"
[ "$(session_auto_bind_meta_slug "$TMP" "held-sid")" = "indigo" ] \
  || fail "held session did not repair with explicit opt-in"
grep -qx 'company_source: device_default' "$TMP/workspace/sessions/held-sid/meta.yaml" \
  || fail "repaired session lost device_default confidence"
pass "held unbound session repairs only with explicit opt-in"

rm -rf "$TMP/workspace/sessions/canonical-fleet"
mkdir -p "$TMP/fake-root/var/lib/hq-agent"
printf '{}\n' > "$TMP/fake-root/var/lib/hq-agent/identity.json"
HQ_AGENT_ROOT_PREFIX="$TMP/fake-root" \
  HQ_DEFAULT_COMPANY_JSON='{"slug":"indigo","enabled":true,"needsChoice":false,"source":"configured"}' \
  session_auto_bind_apply "$TMP" "canonical-fleet"
[ ! -f "$TMP/workspace/sessions/canonical-fleet/meta.yaml" ] \
  || fail "canonical fleet identity path consumed a device default"
pass "canonical /var/lib/hq-agent/identity.json blocks device default"

started_ms="$(node -e 'process.stdout.write(String(Date.now()))')"
HQ_SLOW_DEFAULT=1 session_auto_bind_device_default "$TMP" >/dev/null || true
finished_ms="$(node -e 'process.stdout.write(String(Date.now()))')"
elapsed_ms=$((finished_ms - started_ms))
[ "$elapsed_ms" -lt 3000 ] \
  || fail "device-default lookup exceeded 2s watchdog (${elapsed_ms}ms)"
pass "device-default watchdog enforces a wall-clock ceiling"

rm -rf "$TMP/workspace/sessions/child-sid"
HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"indigo","enabled":false,"needsChoice":false,"source":"disabled"}' \
  session_auto_bind_apply "$TMP" "child-sid"
[ ! -f "$TMP/workspace/sessions/child-sid/meta.yaml" ] \
  || fail "disabled device default must not bind"
pass "disabled device default leaves the session unbound"

HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"indigo","enabled":true,"needsChoice":true,"source":"configured"}' \
  session_auto_bind_apply "$TMP" "child-sid"
[ ! -f "$TMP/workspace/sessions/child-sid/meta.yaml" ] \
  || fail "needsChoice device default must not bind"
pass "needsChoice device default leaves the session unbound"

rm -rf "$TMP/workspace/sessions/validated-sid"
HQ_DEFAULT_COMPANY_JSON='not valid json' \
  session_auto_bind_apply_validated_default "$TMP" "validated-sid" "indigo" "cmp_indigo" 0 false
[ "$(session_auto_bind_meta_slug "$TMP" "validated-sid")" = "indigo" ] \
  || fail "validated default did not bind the supplied slug"
[ "$(session_scope_read "$TMP" "validated-sid")" = "indigo" ] \
  || fail "validated default did not mint scope"
pass "validated default binds without a second device-default read"

# Inventory guard: every validated-default repair must receive both the
# historical-state bit and the opt-in. A held state without opt-in never gains
# meta or scope; with opt-in it carries the lower-confidence repair marker.
mkdir -p "$TMP/work-context/sessions"
printf '{"sessionId":"validated-held","contextStatus":"needs_company"}\n' > "$TMP/work-context/sessions/validated-held.json"
rm -rf "$TMP/workspace/sessions/validated-held"
session_auto_bind_apply_validated_default "$TMP" "validated-held" "indigo" "cmp_indigo" 1 false
[ ! -f "$TMP/workspace/sessions/validated-held/meta.yaml" ] \
  || fail "validated default relabeled a historical held session without opt-in"
session_auto_bind_apply_validated_default "$TMP" "validated-held" "indigo" "cmp_indigo" 1 true
grep -qx 'company_confidence: device_default_repair' "$TMP/workspace/sessions/validated-held/meta.yaml" \
  || fail "validated repair missing lower-confidence marker"
pass "validated historical repair is opt-in and marked lower confidence"

mkdir -p "$TMP/workspace/sessions/validated-stale-alias"
printf 'session_id: validated-stale-alias\ncompany_slug: acme\ncompany_source: session\n' \
  > "$TMP/workspace/sessions/validated-stale-alias/meta.yaml"
session_scope_mint "$TMP" "validated-stale-alias" "acme"
session_auto_bind_apply_validated_default "$TMP" "validated-stale-alias" "Acme" "cmp_acme" 0 false
[ "$(session_auto_bind_meta_slug "$TMP" "validated-stale-alias")" = "Acme" ] \
  || fail "validated exact default left stale alias in session metadata"
grep -qx 'company_source: device_default' \
  "$TMP/workspace/sessions/validated-stale-alias/meta.yaml" \
  || fail "validated exact default did not record its source"
[ "$(session_scope_read "$TMP" "validated-stale-alias")" = "Acme" ] \
  || fail "validated exact default left stale alias capability"
pass "validated exact default repairs stale metadata and capability"

HQ_AGENT_IDENTITY_FILE="$TMP/fleet-identity.json" \
  HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"indigo","enabled":true,"needsChoice":false,"source":"configured"}' \
  session_auto_bind_apply "$TMP" "child-sid"
[ ! -f "$TMP/workspace/sessions/child-sid/meta.yaml" ] \
  || fail "fleet identity must not bind a device default"
pass "fleet identity leaves the session unbound"

unset HQ_DEFAULT_COMPANY_JSON

echo "== Grok SessionStart side-effect bind =="
rm -rf "$TMP/workspace/sessions/grok-sid"
mkdir -p "$TMP/workspace/sessions/grok-sid"
# Adapter needs hook-gate.sh to not fail-open; create a stub gate that exits 0.
cat > "$TMP/.claude/hooks/hook-gate.sh" <<'GATE'
#!/usr/bin/env bash
if [ "${1:-}" = "--lib" ]; then
  return 0 2>/dev/null || exit 0
fi
exit 0
GATE
chmod +x "$TMP/.claude/hooks/hook-gate.sh"
printf '{}\n' > "$TMP/.claude/settings.json"

printf '{"hookEventName":"SessionStart","session_id":"grok-sid","cwd":"%s"}\n' "$TMP" \
  | HQ_SPAWN_COMPANY=indigo HQ_ROOT="$TMP" CLAUDE_PROJECT_DIR="$TMP" \
    bash "$TMP/.grok/hooks/hq-grok-hook-adapter.sh" >/dev/null 2>"$TMP/adapter.err" || true

[ "$(session_auto_bind_meta_slug "$TMP" "grok-sid")" = "indigo" ] \
  || fail "Grok SessionStart did not bind spawn company (err=$(cat "$TMP/adapter.err"))"
payload='{"tool_name":"Read","session_id":"grok-sid","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
rc="$(run_auth "$payload")"
[ "$rc" = "0" ] || fail "Grok SessionStart bind must unblock indigo Read, got $rc err=$(cat "$TMP/err.txt")"
pass "Grok SessionStart binds before Read"

echo "== Codex SessionStart side-effect bind =="
rm -rf "$TMP/workspace/sessions/codex-sid"
mkdir -p "$TMP/workspace/sessions/codex-sid" "$TMP/.codex/hooks" "$TMP/core/scripts/lib"
cp "$ROOT/core/scripts/tests/fixtures/us027-retired/.codex/hooks/hq-codex-hook-adapter.sh" "$TMP/.codex/hooks/"
cp "$ROOT/core/scripts/lib/hook-adapter-core.sh" "$TMP/core/scripts/lib/" 2>/dev/null || true
cp "$ROOT/core/scripts/lib/session-auto-bind.sh" "$TMP/core/scripts/lib/"
cp "$ROOT/core/scripts/lib/session-scope-capability.sh" "$TMP/core/scripts/lib/"
chmod +x "$TMP/.codex/hooks/hq-codex-hook-adapter.sh"
printf '{}\n' > "$TMP/.claude/settings.json"
printf '[]\n' > "$TMP/.claude/hooks/hook-registry.json" 2>/dev/null || true

printf '{"hook_event_name":"SessionStart","session_id":"codex-sid","cwd":"%s"}\n' "$TMP" \
  | HQ_SPAWN_COMPANY=indigo HQ_PARENT_SESSION_ID=parent-sid HQ_ROOT="$TMP" CLAUDE_PROJECT_DIR="$TMP" \
    bash "$TMP/.codex/hooks/hq-codex-hook-adapter.sh" >/dev/null 2>"$TMP/codex-adapter.err" || true

[ "$(session_auto_bind_meta_slug "$TMP" "codex-sid")" = "indigo" ] \
  || fail "Codex SessionStart did not bind spawn company (err=$(cat "$TMP/codex-adapter.err"))"
payload='{"tool_name":"Read","session_id":"codex-sid","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
rc="$(run_auth "$payload")"
[ "$rc" = "0" ] || fail "Codex SessionStart bind must unblock indigo Read, got $rc err=$(cat "$TMP/err.txt")"
pass "Codex SessionStart binds before Read"

echo "== US-251 manifest-based auto-bind cases =="
us251_failures=0
us251_fail() {
  echo "FAIL: US-251 $*" >&2
  us251_failures=$((us251_failures + 1))
}
us251_assert_held_status_stays_unbound() {
  local sid="$1" record="$2" failures_before="$us251_failures"
  printf '%s\n' "$record" > "$TMP/work-context/sessions/$sid.json"
  HQ_WORK_CONTEXT_ROOT="$TMP/work-context" HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 \
    session_auto_bind_apply "$TMP" "$sid" "" "1"
  [ ! -f "$TMP/workspace/sessions/$sid/meta.yaml" ] \
    || us251_fail "held $sid session was manifest auto-bound"
  [ ! -f "$TMP/workspace/sessions/$sid/scope-capability.json" ] \
    || us251_fail "held $sid session minted a scope capability"
  if [ "$us251_failures" = "$failures_before" ]; then
    pass "held $sid session stays unbound"
  fi
  return 0
}
us251_assert_held_status_binds() {
  local sid="$1" record="$2" failures_before="$us251_failures"
  printf '%s\n' "$record" > "$TMP/work-context/sessions/$sid.json"
  HQ_WORK_CONTEXT_ROOT="$TMP/work-context" HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 \
    session_auto_bind_apply "$TMP" "$sid" "" "1"
  [ "$(session_auto_bind_meta_slug "$TMP" "$sid")" = "indigo" ] \
    || us251_fail "held $sid session was not bound to the sole company"
  [ "$(session_scope_read "$TMP" "$sid")" = "indigo" ] \
    || us251_fail "held $sid session did not mint the sole-company scope"
  if [ "$us251_failures" = "$failures_before" ]; then
    pass "held $sid session binds to the sole company"
  fi
  return 0
}

unset HQ_SPAWN_COMPANY HQ_PARENT_SESSION_ID HQ_AGENT_WORKDIR HQ_AGENT_COMPANY_DIR HQ_AGENT_IDENTITY_FILE HQ_AGENT_ROOT_PREFIX HQ_DEFAULT_COMPANY_JSON || true
printf 'companies:\n  _template:\n    name: Template\n  indigo:\n    name: Indigo\n' > "$TMP/companies/manifest.yaml"
HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 session_auto_bind_apply "$TMP" "us251-single-company"
[ "$(session_auto_bind_meta_slug "$TMP" "us251-single-company")" = "indigo" ] \
  || us251_fail "one real manifest company was not written to session metadata"
[ "$(session_scope_read "$TMP" "us251-single-company")" = "indigo" ] \
  || us251_fail "one real manifest company did not mint its scope capability"
payload='{"tool_name":"Read","session_id":"us251-single-company","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
rc="$(run_auth "$payload")"
[ "$rc" = "0" ] \
  || us251_fail "one-company session could not read its settings (status=$rc)"
[ "$(session_auto_bind_meta_slug "$TMP" "us251-single-company")" = "indigo" ] \
  && [ "$(session_scope_read "$TMP" "us251-single-company")" = "indigo" ] \
  && [ "$rc" = "0" ] \
  && pass "one real manifest company binds and permits its settings read"

# feedback_763b7911 (owner decision 2026-11-09): a held or resumed session
# with no company binds the sole manifest company exactly as a new one does,
# whatever its durable Work Context says.
mkdir -p "$TMP/work-context/sessions"
us251_assert_held_status_binds "us251-held-needs-company" \
  '{"sessionId":"us251-held-needs-company","contextStatus":"needs_company"}'
us251_assert_held_status_binds "us251-held-company-conflict" \
  '{"sessionId":"us251-held-company-conflict","contextStatus":"company_conflict"}'
us251_assert_held_status_binds "us251-held-bound" \
  '{"sessionId":"us251-held-bound","contextStatus":"bound"}'
us251_assert_held_status_binds "us251-held-unresolved" \
  '{"sessionId":"us251-held-unresolved","contextStatus":"unresolved"}'
us251_assert_held_status_binds "us251-held-unreadable-status" \
  '{"sessionId":"us251-held-unreadable-status","contextStatus":'
grep -qx 'company_source: manifest_single_company' \
  "$TMP/workspace/sessions/us251-held-needs-company/meta.yaml" \
  || us251_fail "held session bind did not record its manifest source"
[ ! -e "$TMP/workspace/sessions/us251-held-needs-company/.company-lock-set.lock" ] \
  || us251_fail "held session bind left the session company lock behind"

# The case the report hit: SessionStart ran before, so meta.yaml exists with no
# company (or an empty company_slug line) and the session is held.
mkdir -p "$TMP/workspace/sessions/us251-held-resumed" "$TMP/workspace/sessions/us251-held-empty-slug"
printf 'session_id: us251-held-resumed\nstarted_at: "2026-11-01T09:00:00Z"\nsenior: user\n' \
  > "$TMP/workspace/sessions/us251-held-resumed/meta.yaml"
printf 'session_id: us251-held-empty-slug\ncompany_slug: \nsenior: user\n' \
  > "$TMP/workspace/sessions/us251-held-empty-slug/meta.yaml"
for sid in us251-held-resumed us251-held-empty-slug; do
  printf '{"sessionId":"%s","contextStatus":"needs_company"}\n' "$sid" > "$TMP/work-context/sessions/$sid.json"
  HQ_WORK_CONTEXT_ROOT="$TMP/work-context" HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 \
    session_auto_bind_apply "$TMP" "$sid"
  [ "$(session_auto_bind_meta_slug "$TMP" "$sid")" = "indigo" ] \
    || us251_fail "resumed $sid session with an existing meta.yaml was not bound"
  [ "$(session_scope_read "$TMP" "$sid")" = "indigo" ] \
    || us251_fail "resumed $sid session did not mint the sole-company scope"
  [ "$(grep -c '^company_slug:' "$TMP/workspace/sessions/$sid/meta.yaml")" = "1" ] \
    || us251_fail "resumed $sid session meta.yaml has a duplicate company_slug line"
done
payload='{"tool_name":"Read","session_id":"us251-held-resumed","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
rc="$(run_auth "$payload")"
[ "$rc" = "0" ] || us251_fail "resumed one-company session could not read its settings (status=$rc)"
[ "$us251_failures" -eq 0 ] && pass "resumed held sessions bind the sole company and pass the scope hook"

printf 'companies:\n  _template:\n    name: Template\n  indigo:\n    name: Indigo\nsettings:\n  mode: strict\n' \
  > "$TMP/companies/manifest.yaml"
HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 session_auto_bind_apply "$TMP" "us251-wrapped-trailing-settings"
[ "$(session_auto_bind_meta_slug "$TMP" "us251-wrapped-trailing-settings")" = "indigo" ] \
  || us251_fail "wrapped manifest trailing settings key prevented single-company bind"
[ "$(session_scope_read "$TMP" "us251-wrapped-trailing-settings")" = "indigo" ] \
  || us251_fail "wrapped manifest trailing settings key did not mint the company scope"
[ "$(session_auto_bind_meta_slug "$TMP" "us251-wrapped-trailing-settings")" = "indigo" ] \
  && [ "$(session_scope_read "$TMP" "us251-wrapped-trailing-settings")" = "indigo" ] \
  && pass "wrapped manifest ignores trailing settings when counting companies"

printf 'companies:\n  indigo:\n    name: Indigo\n  otherco:\n    name: Other\n' > "$TMP/companies/manifest.yaml"
session_auto_bind_apply "$TMP" "us251-multiple-companies"
[ ! -f "$TMP/workspace/sessions/us251-multiple-companies/meta.yaml" ] \
  || us251_fail "multiple real manifest companies auto-bound session metadata"
[ ! -f "$TMP/workspace/sessions/us251-multiple-companies/scope-capability.json" ] \
  || us251_fail "multiple real manifest companies minted a scope capability"
payload='{"tool_name":"Read","session_id":"us251-multiple-companies","cwd":"'"$TMP"'","tool_input":{"file_path":"'"$TMP"'/companies/indigo/settings/foo.yaml"}}'
rc="$(run_auth "$payload")"
[ "$rc" = "2" ] \
  || us251_fail "multiple-company session refusal changed (status=$rc)"
grep -Fq 'Session has no company_slug bound.' "$TMP/err.txt" \
  || us251_fail "multiple-company session did not retain the unbound refusal"
[ ! -f "$TMP/workspace/sessions/us251-multiple-companies/meta.yaml" ] \
  && [ ! -f "$TMP/workspace/sessions/us251-multiple-companies/scope-capability.json" ] \
  && [ "$rc" = "2" ] \
  && grep -Fq 'Session has no company_slug bound.' "$TMP/err.txt" \
  && pass "multiple real companies remain unbound and keep the settings refusal"

printf 'companies:\n  _template:\n    name: Template\n' > "$TMP/companies/manifest.yaml"
session_auto_bind_apply "$TMP" "us251-template-only"
[ ! -f "$TMP/workspace/sessions/us251-template-only/meta.yaml" ] \
  || us251_fail "_template was treated as a real company"
[ ! -f "$TMP/workspace/sessions/us251-template-only/scope-capability.json" ] \
  || us251_fail "_template minted a scope capability"
[ ! -f "$TMP/workspace/sessions/us251-template-only/meta.yaml" ] \
  && [ ! -f "$TMP/workspace/sessions/us251-template-only/scope-capability.json" ] \
  && pass "_template alone does not auto-bind"

printf 'companies:\n  indigo:\n    name: Indigo\n' > "$TMP/companies/manifest.yaml"
mkdir -p "$TMP/workspace/sessions/us251-already-bound"
printf 'session_id: us251-already-bound\ncompany_slug: otherco\ncompany_source: session\n' \
  > "$TMP/workspace/sessions/us251-already-bound/meta.yaml"
session_scope_mint "$TMP" "us251-already-bound" "otherco"
session_auto_bind_apply "$TMP" "us251-already-bound"
[ "$(session_auto_bind_meta_slug "$TMP" "us251-already-bound")" = "otherco" ] \
  || us251_fail "single-company fallback replaced an existing company in metadata"
[ "$(session_scope_read "$TMP" "us251-already-bound")" = "otherco" ] \
  || us251_fail "single-company fallback replaced an existing scope capability"
[ "$(session_auto_bind_meta_slug "$TMP" "us251-already-bound")" = "otherco" ] \
  && [ "$(session_scope_read "$TMP" "us251-already-bound")" = "otherco" ] \
  && pass "existing company binding remains unchanged"

echo "== feedback_763b7911 held-session sole-company cases =="
failures_before_763="$us251_failures"
mkdir -p "$TMP/work-context/sessions"

# Held session, two real companies: never binds.
printf 'companies:\n  indigo:\n    name: Indigo\n  otherco:\n    name: Other\n' > "$TMP/companies/manifest.yaml"
printf '{"sessionId":"f763-held-two","contextStatus":"needs_company"}\n' > "$TMP/work-context/sessions/f763-held-two.json"
mkdir -p "$TMP/workspace/sessions/f763-held-two"
printf 'session_id: f763-held-two\nsenior: user\n' > "$TMP/workspace/sessions/f763-held-two/meta.yaml"
HQ_WORK_CONTEXT_ROOT="$TMP/work-context" HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 \
  session_auto_bind_apply "$TMP" "f763-held-two"
[ -z "$(session_auto_bind_meta_slug "$TMP" "f763-held-two")" ] \
  || us251_fail "held session with two companies was bound"
[ ! -f "$TMP/workspace/sessions/f763-held-two/scope-capability.json" ] \
  || us251_fail "held session with two companies minted a scope capability"

# Fleet machine, one company: never binds, held or new.
printf 'companies:\n  indigo:\n    name: Indigo\n' > "$TMP/companies/manifest.yaml"
printf '{"sessionId":"f763-fleet-held","contextStatus":"needs_company"}\n' > "$TMP/work-context/sessions/f763-fleet-held.json"
for sid in f763-fleet-held f763-fleet-new; do
  HQ_AGENT_WORKDIR="$TMP/agent-workdir" HQ_WORK_CONTEXT_ROOT="$TMP/work-context" HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 \
    session_auto_bind_apply "$TMP" "$sid"
  [ ! -f "$TMP/workspace/sessions/$sid/meta.yaml" ] \
    || us251_fail "fleet $sid session was bound to the manifest company"
  [ ! -f "$TMP/workspace/sessions/$sid/scope-capability.json" ] \
    || us251_fail "fleet $sid session minted a scope capability"
done
mkdir -p "$TMP/fake-root/var/lib/hq-agent"
printf '{}\n' > "$TMP/fake-root/var/lib/hq-agent/identity.json"
HQ_AGENT_ROOT_PREFIX="$TMP/fake-root" HQ_WORK_CONTEXT_ROOT="$TMP/work-context" HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 \
  session_auto_bind_apply "$TMP" "f763-fleet-held"
[ ! -f "$TMP/workspace/sessions/f763-fleet-held/meta.yaml" ] \
  || us251_fail "canonical fleet identity held session was bound to the manifest company"

# An explicit bind is never replaced: a held session already bound to another
# real company (hq-session.sh set), or to personal, keeps it.
for pair in "f763-explicit-otherco:otherco" "f763-explicit-personal:personal"; do
  sid="${pair%%:*}"; bound="${pair#*:}"
  mkdir -p "$TMP/workspace/sessions/$sid"
  printf 'session_id: %s\ncompany_slug: %s\ncompany_source: explicit\n' "$sid" "$bound" \
    > "$TMP/workspace/sessions/$sid/meta.yaml"
  session_scope_mint "$TMP" "$sid" "$bound"
  printf '{"sessionId":"%s","contextStatus":"needs_company"}\n' "$sid" > "$TMP/work-context/sessions/$sid.json"
  HQ_WORK_CONTEXT_ROOT="$TMP/work-context" HQ_SESSION_AUTO_BIND_SKIP_DEVICE_DEFAULT=1 \
    session_auto_bind_apply "$TMP" "$sid"
  [ "$(session_auto_bind_meta_slug "$TMP" "$sid")" = "$bound" ] \
    || us251_fail "held $sid explicit bind was replaced in metadata"
  [ "$(session_scope_read "$TMP" "$sid")" = "$bound" ] \
    || us251_fail "held $sid explicit bind was replaced in its scope capability"
done

# A bind that lands after the resolver looked is read again under the lock and
# kept: call the locked writer as the resolver would, after hq-session.sh bound.
mkdir -p "$TMP/workspace/sessions/f763-race"
printf 'session_id: f763-race\ncompany_slug: otherco\ncompany_source: explicit\n' \
  > "$TMP/workspace/sessions/f763-race/meta.yaml"
session_scope_mint "$TMP" "f763-race" "otherco"
session_auto_bind_apply_manifest_locked "$TMP" "f763-race" "indigo" false
[ "$(session_auto_bind_meta_slug "$TMP" "f763-race")" = "otherco" ] \
  || us251_fail "a bind that landed before the locked write was replaced in metadata"
[ "$(session_scope_read "$TMP" "f763-race")" = "otherco" ] \
  || us251_fail "a bind that landed before the locked write was replaced in its scope"
[ ! -e "$TMP/workspace/sessions/f763-race/.company-lock-set.lock" ] \
  || us251_fail "the locked writer left the session company lock behind"

# A device default still never relabels a held session without the opt-in.
printf '{"sessionId":"f763-held-device","contextStatus":"needs_company"}\n' > "$TMP/work-context/sessions/f763-held-device.json"
printf 'companies:\n  indigo:\n    name: Indigo\n  otherco:\n    name: Other\n' > "$TMP/companies/manifest.yaml"
HQ_WORK_CONTEXT_ROOT="$TMP/work-context" \
  HQ_DEFAULT_COMPANY_JSON='{"enabled":true,"source":"configured","slug":"indigo","needsChoice":false}' \
  session_auto_bind_apply "$TMP" "f763-held-device"
[ ! -f "$TMP/workspace/sessions/f763-held-device/meta.yaml" ] \
  || us251_fail "held session was relabeled by a device default without the repair opt-in"

[ "$us251_failures" = "$failures_before_763" ] && pass "feedback_763b7911: held sessions bind only the sole company, never on fleet, never over a bind"

[ "$us251_failures" -eq 0 ] || exit 1
echo "session-auto-bind: all passed"
