#!/usr/bin/env bash
# Regression: /deploy Step A.5 uses native `hq deploy resolve-org` (hq-cli 5.345.319+)
# for both human (prs_) and agent (agt_) callers, and the deleted
# .claude/skills/deploy/scripts/resolve-deploy-org.sh script is absent.
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
SKILL="$ROOT/.claude/skills/deploy/SKILL.md"
OLD_SRC="$ROOT/.claude/skills/deploy/scripts/resolve-deploy-org.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "  ok: $*"; }

[ ! -e "$OLD_SRC" ] || fail "retired resolve-deploy-org.sh must be deleted (US-068)"
pass "retired resolve-deploy-org.sh is absent"

grep -qF 'ORG_JSON=$(hq deploy resolve-org --fetch) || exit 1' "$SKILL" \
  || fail "SKILL A.5 must run hq deploy resolve-org --fetch"
! grep -qF 'resolve-deploy-org.sh' "$SKILL" \
  || fail "SKILL.md must not reference retired resolve-deploy-org.sh"
grep -qF 'hq deploy password set "$APP_ID"' "$SKILL" \
  || fail "SKILL C.3a must run standalone hq deploy password set"
! grep -qF 'password-helper.sh' "$SKILL" \
  || fail "SKILL.md must not reference password-helper.sh"
pass "SKILL.md A.5 and C.3a wire native hq deploy resolve-org and hq deploy password set"

# Static security invariants for SKILL.md A.5 (no eval, no curl capture, no Bearer $JWT, jq --arg prefs, CTA handlers)
A5_SECTION="$(awk '/^### A\.5 —/{on=1} on{print} on && /^### A\.6 —/{exit}' "$SKILL")"
! printf '%s\n' "$A5_SECTION" | grep -qF 'eval "$(' || fail "SKILL A.5 must not use eval \"\$(\""
! printf '%s\n' "$A5_SECTION" | grep -qF '=$(curl' || fail "SKILL A.5 must not capture curl output"
! printf '%s\n' "$A5_SECTION" | grep -qF 'Bearer $JWT' || fail "SKILL A.5 must not pass Bearer \$JWT in shell"
grep -qF "jq -n --arg slug \"\$ORG_SLUG\" '{defaultOrg:\$slug}' > \"\$PREFS\"" "$SKILL" \
  || fail "SKILL A.5 must write deploy-prefs.json with jq -n --arg"
! grep -qF "printf '{\"defaultOrg\"" "$SKILL" \
  || fail "SKILL A.5 must not write deploy-prefs.json with printf"
grep -qF 'machine_no_orgs)' "$SKILL" || fail "SKILL.md must handle machine_no_orgs)"
grep -qF 'missing_dependency)' "$SKILL" || fail "SKILL.md must handle missing_dependency)"
pass "SKILL.md A.5 security invariants and CTA handlers verified"

# Fail closed in CI if installed hq is missing or older than 5.345.319
# shellcheck source=../lib/hq-cli-floor.sh
. "$ROOT/core/scripts/lib/hq-cli-floor.sh"
if ! command -v hq >/dev/null 2>&1 || ! hq_cli_floor_check "resolve-deploy-org.test.sh" "5.345.319" >/dev/null 2>&1; then
  if [ "${CI:-}" = "true" ] || [ "${CI:-}" = "1" ]; then
    fail "CI requires hq-cli >= 5.345.319 for native hq deploy resolve-org tests"
  fi
  echo "SKIP: installed hq is older than 5.345.319"
  exit 0
fi

echo "[1] AGENT single active membership -> resolves orgSlug"
OUT="$(printf '{"memberships":[{"companyUid":"cmp_1","companySlug":"nanit","status":"active"}]}\n' \
  | DEPLOY_IDENTITY=machine hq deploy resolve-org --json)"
[ "$(printf '%s' "$OUT" | jq -r '.orgSlug')" = "nanit" ] || fail "agent single active: $OUT"
[ "$(printf '%s' "$OUT" | jq -r '.personalScope')" = "" ] || fail "agent must not downgrade to personal: $OUT"
pass "agent single active -> orgSlug=nanit"

echo "[2] human single active membership -> resolves orgSlug"
OUT="$(printf '{"memberships":[{"companyUid":"cmp_2","companySlug":"acme","status":"active"}]}\n' \
  | DEPLOY_IDENTITY=person hq deploy resolve-org --json)"
[ "$(printf '%s' "$OUT" | jq -r '.orgSlug')" = "acme" ] || fail "human single active: $OUT"
pass "human single active -> orgSlug=acme"

echo "[3] human no active membership -> personal scope"
OUT="$(printf '{"memberships":[]}\n' | DEPLOY_IDENTITY=person hq deploy resolve-org --json)"
[ "$(printf '%s' "$OUT" | jq -r '.personalScope')" = "true" ] || fail "human no-orgs: $OUT"
[ "$(printf '%s' "$OUT" | jq -r '.state')" = "no-orgs" ] || fail "human no-orgs state: $OUT"
pass "human no active membership -> personal / no-orgs"

echo "[4] machine no active membership -> machine_no_orgs, never personal"
OUT="$(printf '{"memberships":[]}\n' | DEPLOY_IDENTITY=machine hq deploy resolve-org --json)"
[ "$(printf '%s' "$OUT" | jq -r '.personalScope')" = "" ] || fail "machine must not get personalScope: $OUT"
[ "$(printf '%s' "$OUT" | jq -r '.state')" = "machine_no_orgs" ] || fail "machine state: $OUT"
pass "machine no active membership -> machine_no_orgs"

echo "[5] multi active membership -> multi-org with activeSlugs"
OUT="$(printf '{"memberships":[{"companyUid":"c1","companySlug":"alpha","status":"active"},{"companyUid":"c2","companySlug":"beta","status":"active"}]}\n' \
  | DEPLOY_IDENTITY=person hq deploy resolve-org --json)"
[ "$(printf '%s' "$OUT" | jq -r '.state')" = "multi-org" ] || fail "multi-org state: $OUT"
[ "$(printf '%s' "$OUT" | jq -r '.activeSlugs')" = "alpha, beta" ] || fail "multi-org slugs: $OUT"
pass "multi active -> multi-org (alpha, beta)"

echo "[6] invalid VAULT_API_URL with --fetch -> exits 2 before any token is read"
rc=0
VAULT_API_URL='http://evil.example/path' hq deploy resolve-org --fetch >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "bad VAULT_API_URL should exit 2 (got $rc)"
pass "invalid VAULT_API_URL refused (exit 2)"

echo "ALL PASS: resolve-deploy-org (native hq deploy resolve-org)"
