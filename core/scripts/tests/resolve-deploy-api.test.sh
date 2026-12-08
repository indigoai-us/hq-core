#!/usr/bin/env bash
# Regression: .claude/skills/deploy/scripts/resolve-deploy-api.sh (forwarder to
# hq core deploy-resolve-api) MUST always print a non-empty hq-deploy API base
# for valid installs, enforce the HQ-root manifest & host allowlist, and refuse
# untrusted HQ_DEPLOY_API overrides.
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
SRC="$ROOT/.claude/skills/deploy/scripts/resolve-deploy-api.sh"
DEFAULT="https://api.hq.work"
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "  ok: $*"; }
[ -f "$SRC" ] || fail "resolve-deploy-api.sh not found at $SRC"

# Skip live native checks if installed hq is older than 5.345.312
# shellcheck source=../lib/hq-cli-floor.sh
. "$ROOT/core/scripts/lib/hq-cli-floor.sh"
if ! command -v hq >/dev/null 2>&1 || ! hq_cli_floor_check "resolve-deploy-api.test.sh" "5.345.312" >/dev/null 2>&1; then
  echo "SKIP: installed hq is older than 5.345.312"
  exit 0
fi

unset HQ_ROOT
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

echo "[1] fresh install (no manifest, no \$HQ_DEPLOY_API) → public default, never empty"
out="$(cd "$TMP" && env -u HQ_DEPLOY_API bash "$SRC")"
[ -n "$out" ] || fail "resolver printed an EMPTY base (would stall /deploy at Phase C)"
[ "$out" = "$DEFAULT" ] || fail "fresh-install fallback was '$out', expected '$DEFAULT'"
pass "fresh install → $out"

echo "[2] \$HQ_DEPLOY_API allowlist: untrusted host refused, allowlisted host wins"
if (cd "$TMP" && HQ_DEPLOY_API='https://override.example.com' bash "$SRC" >/dev/null 2>&1); then
  fail "untrusted HQ_DEPLOY_API override should be refused"
fi
out="$(cd "$TMP" && HQ_DEPLOY_API="$DEFAULT" bash "$SRC")"
[ "$out" = "$DEFAULT" ] || fail "allowlisted env override not honored: got '$out'"
pass "untrusted host refused; allowlisted env override → $out"

echo "[3] HQ-root companies/manifest.yaml endpoint → tenant override wins over the default"
mkdir -p "$TMP/hqtree/core" "$TMP/hqtree/companies/sub/proj"
printf 'version: 1\n' > "$TMP/hqtree/core/core.yaml"
printf 'services:\n  hq-deploy:\n    endpoint: https://tenant.example.com\n' > "$TMP/hqtree/companies/manifest.yaml"
# resolve from a nested cwd inside the HQ root
out="$(cd "$TMP/hqtree/companies/sub/proj" && env -u HQ_DEPLOY_API bash "$SRC")"
[ "$out" = "https://tenant.example.com" ] || fail "manifest endpoint not resolved: got '$out'"
# HQ_DEPLOY_API matching the manifest host is also allowed
out="$(cd "$TMP/hqtree/companies/sub/proj" && HQ_DEPLOY_API='https://tenant.example.com' bash "$SRC")"
[ "$out" = "https://tenant.example.com" ] || fail "manifest-matching env override not honored: got '$out'"
pass "manifest endpoint → $out"

echo "[4] nounset-safe: runs under set -u with \$HQ_DEPLOY_API unset, no unbound abort"
out="$(cd "$TMP" && env -u HQ_DEPLOY_API bash -c "set -u; bash '$SRC'" 2>&1)"
printf '%s' "$out" | grep >/dev/null -i 'unbound variable' && fail "aborts with unbound variable under set -u: $out"
[ "$out" = "$DEFAULT" ] || fail "set -u run did not resolve cleanly: got '$out'"
pass "nounset-safe → $out"

echo "[5] forwarder contract: forwards to hq core deploy-resolve-api and checks floor"
grep -qF 'exec hq core deploy-resolve-api "$@"' "$SRC" \
  || fail "resolve-deploy-api.sh must forward to hq core deploy-resolve-api"
grep -qF 'hq_cli_floor_check resolve-deploy-api.sh 5.345.312' "$SRC" \
  || fail "resolve-deploy-api.sh must check floor 5.345.312"
SUMMARY="$ROOT/.claude/skills/project-summary/scripts/deploy-summary.sh"
grep -qF 'API="${API:-https://api.hq.work}"' "$SUMMARY" \
  || fail "deploy-summary.sh public default is not reconciled with the resolver"
pass "forwarder contract + deploy-summary.sh default present"

echo "[6] older config: a manifest or env override naming api.indigo-hq.com still wins"
printf 'services:\n  hq-deploy:\n    endpoint: https://api.indigo-hq.com\n' > "$TMP/hqtree/companies/manifest.yaml"
out="$(cd "$TMP/hqtree/companies/sub/proj" && env -u HQ_DEPLOY_API bash "$SRC")"
[ "$out" = "https://api.indigo-hq.com" ] || fail "legacy manifest endpoint not honored: got '$out'"
out="$(cd "$TMP" && HQ_DEPLOY_API='https://api.indigo-hq.com' bash "$SRC")"
[ "$out" = "https://api.indigo-hq.com" ] || fail "legacy env override not honored: got '$out'"
pass "legacy api.indigo-hq.com overrides → $out"

echo "ALL PASS: resolve-deploy-api"
