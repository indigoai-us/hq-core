#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
. "$(dirname "${BASH_SOURCE[0]}")/lib/session-native-prerequisite.sh"
session_native_available "$ROOT/core/scripts/lib/hq-cli-floor.sh" "hq-session-lock-serialization" || exit 0

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/core/scripts/lib" "$TMP/core/scripts" "$TMP/.codex/hooks" \
  "$TMP/workspace/sessions/sid-lock" "$TMP/companies/acme" "$TMP/companies/beta" "$TMP/companies/gamma" "$TMP/home"
cp "$ROOT/core/scripts/hq-session.sh" "$TMP/core/scripts/"
cp "$ROOT/core/scripts/lib/hq-cli-floor.sh" "$TMP/core/scripts/lib/"
printf 'version: 1\n' > "$TMP/core/core.yaml"
printf 'companies:\n  acme:\n    name: Acme\n  beta:\n    name: Beta\n  gamma:\n    name: Gamma\n' > "$TMP/companies/manifest.yaml"
cp "$ROOT/core/scripts/lib/session-scope-capability.sh" "$ROOT/core/scripts/lib/session-id.sh" "$TMP/core/scripts/lib/"
cp "$ROOT/core/scripts/hqd-hook-flag-cache-lib.sh" "$TMP/core/scripts/"
printf '%s\n' 'process.stdout.write("true")' > "$TMP/.codex/hooks/codex-explicit-path-flag.cjs"
HOME="$TMP/home" HQ_ROOT="$TMP" \
  "$TMP/core/scripts/hq-session.sh" --session-id sid-lock set company_slug acme >/dev/null

lock="$TMP/workspace/sessions/sid-lock/.company-lock-set.lock"
mkdir "$lock"
printf '%s\n' "$$" > "$lock/pid"
cp "$TMP/workspace/sessions/sid-lock/meta.yaml" "$TMP/before"
if HOME="$TMP/home" HQ_ROOT="$TMP" HQ_SESSION_LOCK_TRIES=1 \
  "$TMP/core/scripts/hq-session.sh" --session-id sid-lock add company beta >/dev/null 2>&1; then
  echo "FAIL: add company ignored the held per-session lock" >&2
  exit 1
fi
cmp "$TMP/before" "$TMP/workspace/sessions/sid-lock/meta.yaml"
rm "$lock/pid"
rmdir "$lock"
HOME="$TMP/home" HQ_ROOT="$TMP" \
  "$TMP/core/scripts/hq-session.sh" --session-id sid-lock add company beta >/dev/null

# Verify a concurrent writer waits while the lock is held and succeeds once released.
mkdir "$lock"
printf '%s\n' "$$" > "$lock/pid"
HOME="$TMP/home" HQ_ROOT="$TMP" \
  "$TMP/core/scripts/hq-session.sh" --session-id sid-lock add company gamma >/dev/null &
pid=$!
sleep 0.5
if ! kill -0 "$pid" 2>/dev/null; then
  echo "FAIL: add company did not wait on the held per-session lock" >&2
  exit 1
fi
rm "$lock/pid"
rmdir "$lock"
wait "$pid"
grep -Fq "gamma" "$TMP/workspace/sessions/sid-lock/meta.yaml" || {
  echo "FAIL: gamma was not recorded after waiting for the per-session lock" >&2
  exit 1
}
echo "PASS: hq-session-lock-serialization.test.sh (held lock prevents changes and waiting writer succeeds on release)"
