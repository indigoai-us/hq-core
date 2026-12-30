#!/usr/bin/env bash
# hq-core: public
# Runs hq-sync-run.sh against a fake `hq` in a temp home. Never syncs anything.
# The fake's messages are copied from hq-cli src/commands/cloud.ts,
# cloud-off-gate.ts and sync-engine-handoff.ts.
set -euo pipefail

HQ_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
RUN="$HQ_SRC/.claude/skills/hq-sync/scripts/hq-sync-run.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
pass=0
fail() { echo "FAIL: $*" >&2; echo "--- output:" >&2; cat "$TMP/out" >&2; exit 1; }
ok() { pass=$((pass+1)); printf '  ok %s\n' "$1"; }

mkdir -p "$TMP/bin" "$TMP/home/.hq" "$TMP/hq/core/scripts/lib"
cp "$HQ_SRC/core/scripts/hq-cli-floor-check.sh" "$TMP/hq/core/scripts/"
cp "$HQ_SRC/core/scripts/lib/hq-cli-floor.sh" "$TMP/hq/core/scripts/lib/"
: > "$TMP/hq/core/core.yaml"
echo '{}' > "$TMP/home/.hq/cognito-tokens.json"

# Answers from $CASE/<leg>.{out,err,rc} for --all, $CASE/<vault>.{out,err,rc} for one.
cat > "$TMP/bin/hq" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$CASE/calls"
[ "$1" = "--version" ] && { cat "$CASE/version" 2>/dev/null || echo 5.345.404; exit 0; }
if [ "$1 ${2:-}" = "sync-core status" ]; then cat "$CASE/state" 2>/dev/null || echo null; exit 0; fi
[ "$1" = "sync" ] || exit 0
name="$2"
while [ $# -gt 0 ]; do
  case "$1" in --company) name="$2" ;; --personal) name="personal" ;; esac
  shift
done
cat "$CASE/$name.out" 2>/dev/null
cat "$CASE/$name.err" >&2 2>/dev/null
exit "$(cat "$CASE/$name.rc" 2>/dev/null || echo 0)"
FAKE
chmod +x "$TMP/bin/hq"

new_case() {
  CASE="$TMP/$1"; export CASE
  mkdir -p "$CASE"
  printf '  ✓ personal: 0 file(s), 0 B, 9 skipped, 0 deleted, 0 conflict(s)\n\nPushed 0 file(s) (0 B) across 1 target(s)\n' > "$CASE/push.out"
  printf '  ✓ personal: 0 file(s), 0 B, 9 skipped, 0 conflict(s)\n\nPulled 0 file(s) (0 B) across 1 target(s); 0 conflict(s); 0 error(s)\n' > "$CASE/pull.out"
}
sync_now() {
  rc=0
  (cd "$TMP/hq" && HOME="$TMP/home" XDG_CACHE_HOME="$CASE/cache" PATH="$TMP/bin:$PATH" bash "$RUN" "$@") > "$TMP/out" 2>&1 || rc=$?
}
has() { grep -qF -- "$1" "$TMP/out" || fail "$CASE: expected: $1"; }
hasnt() { ! grep -qF -- "$1" "$TMP/out" || fail "$CASE: must not say: $1"; }
code() { [ "$rc" = "$1" ] || fail "$CASE: expected exit $1, got $rc"; }
handover() { # <vault> <first line>
  echo 3 > "$CASE/$1.rc"
  printf '%s\n`hq sync now` runs the old sync, so it was refused immediately and moved nothing itself. Your local files are unchanged.\nTo see what the new sync is doing, run `hq sync-core status`.\n' "$2" > "$CASE/$1.err"
}
E="This company (acme) syncs with the new sync engine"
STATE='{"vaults":[{"uid":"cmp_a","kind":"company","slug":"acme","phase":"full"}]}'

new_case not-moved
printf '  ✓ acme: 2 file(s), 10 B, 0 skipped, 0 conflict(s)\n\nPulled 2 file(s) (10 B) across 1 target(s); 0 conflict(s); 0 error(s)\n' > "$CASE/pull.out"
sync_now; code 0; has "acme: 2 file(s)"; hasnt "new sync"
grep -q "qmd-reindex-after-sync" "$CASE/calls" || fail "a pull that brought files refreshes search"
ok "a company that has not moved syncs right here"

new_case moved; echo "$STATE" > "$CASE/state"
printf '  Skipped:  acme, cmp_a (sync is off on this computer)\n' >> "$CASE/pull.out"
handover acme "$E; started a sync now."
sync_now; code 0; has "acme is syncing now."; has "this command moved nothing"; hasnt "Left alone"; hasnt "not in a company"
ok "a moved company is handed over, and nothing is claimed as moved"

new_case flag-on; echo '{"vaults":[],"rolloutFlagOn":[{"uid":"cmp_a","slug":"acme"}]}' > "$CASE/state"
handover acme "$E. Asked HQ to finish setting it up on this computer; it starts syncing once that is done."
sync_now; code 0; has "acme is moving to the new sync."
ok "a company switched over but not set up here says it is moving"

new_case refused; echo 1 > "$CASE/push.rc"; echo 1 > "$CASE/pull.rc"
for leg in push pull; do printf '  ✓ beta: 1 file(s), 5 B, 0 skipped, 0 conflict(s)\n  ✗ acme: This vault now syncs with the new engine.\n\nPulled 1 file(s) (5 B) across 2 target(s); 0 conflict(s); 1 error(s)\n' > "$CASE/$leg.out"; done
handover acme "Started HQ's background service.
$E. Asked HQ to finish setting it up on this computer; it starts syncing once that is done."
sync_now; code 0; has "beta: 1 file(s)"; has "acme is moving to the new sync."; hasnt "error"; hasnt "did not finish"
grep -q "^sync pull --all" "$CASE/calls" || fail "a refused upload must not stop the downloads"
ok "a company the server refuses is handed over while the others still sync"

new_case service-down; echo "$STATE" > "$CASE/state"
handover acme "$E, but HQ's background service is not running, so no sync was started. Open HQ, or run \`hq daemon start\`."
sync_now; code 3; has "Open the HQ app to start it."; has "did not finish"; hasnt "hq daemon start"
ok "a stopped background service is not a success"

new_case engine-stopped; echo "$STATE" > "$CASE/state"
handover acme "$E, but it is not running on this computer right now (crashed), so no sync was started."
sync_now; code 3; has "(crashed)"
ok "a stopped new sync gives hq's reason"

new_case really-failed; echo 1 > "$CASE/push.rc"
printf '  ✗ acme: socket hang up\n\nPushed 0 file(s)\n' > "$CASE/push.out"
echo 1 > "$CASE/acme.rc"; printf '\n✗ Sync now failed: socket hang up\n' > "$CASE/acme.err"
sync_now; code 3; has "acme: socket hang up"
ok "a real failure keeps its reason"

# The next cases use the rows and lines of hq-cli src/commands/sync-on-new-engine.ts.
new_case still-syncing; echo "$STATE" > "$CASE/state"; echo 4 > "$CASE/acme.rc"
printf '⚠ acme is not finished yet: 3 uploaded so far, 1 file to go. It goes on in the background.\nNote: new sync does not use --lock-timeout (it waits for new sync to finish).\n' > "$CASE/acme.err"
for d in both push pull; do
  sync_now --direction "$d"; code 0; has "=== Still syncing ==="; has "  - acme is not finished yet: 3 uploaded so far, 1 file to go."
  has "Not finished yet: some files have not synced."
  hasnt "Did not sync"; hasnt "no reason"; hasnt "did not finish"; hasnt "moved nothing"; hasnt "Note:"
done
ok "one company that is still syncing is not a failure"

new_case all-still-syncing; echo "$STATE" > "$CASE/state"
for leg in push pull; do echo 4 > "$CASE/$leg.rc"; printf '  ✓ personal: up to date.\n  ⚠ acme: not finished yet: 1 file to go. It goes on in the background.\n' > "$CASE/$leg.out"; done
sync_now; code 0; has "acme: not finished yet: 1 file to go."; has "Not finished yet: some files have not synced."
hasnt "did not finish"; hasnt "could not start"
! grep -q -- "--company acme" "$CASE/calls" || fail "a company with a row must not be asked again"
ok "companies that are still syncing do not fail the whole run"

new_case mixed; echo 1 > "$CASE/push.rc"
printf '  ⚠ beta: not finished yet: 1 file to go. It goes on in the background.\n  ✗ acme: not synced: this computer could not reach HQ.\n' > "$CASE/push.out"
sync_now; code 0; has "beta: not finished yet"; has "acme synced on a second try."; hasnt "did not finish"
echo 1 > "$CASE/acme.rc"; echo '✗ acme was not synced. Sync is paused, and HQ could not start a single sync.' > "$CASE/acme.err"
sync_now; code 3; has "=== Did not sync ==="; has "HQ could not start a single sync"; hasnt "no reason"
ok "a failed company still fails next to one that is still syncing"

new_case files-left-behind; echo "$STATE" > "$CASE/state"
printf '⚠ acme: 2 files changed here did not go up: you can read it, but not change it.\n  The rest is synced: 4 uploaded.\n' > "$CASE/acme.out"
sync_now; code 0; has "acme: 2 files changed here did not go up"; has "The rest is synced"; hasnt "second try"
ok "a sync that left files here says how many"

new_case old-sync-warning; echo "$STATE" > "$CASE/state"
printf '✓ Sync complete\n⚠ 2 deletion(s) held: an unattended sync never deletes a file another member created\n' > "$CASE/acme.out"
sync_now; code 0; has "acme synced on a second try."; hasnt "Not finished yet"
ok "another warning of the old sync does not replace the result"

new_case stopped-part-way; echo 1 > "$CASE/push.rc"
printf '  ⚠ acme: 1 file(s), 5 B, 0 skipped, 0 deleted, 1 conflict(s)\n\nPushed 1 file(s)\n' > "$CASE/push.out"
sync_now; code 3; has "did not finish"
ok "any other warning of a failed run still needs attention"

new_case engine-paused; echo "$STATE" > "$CASE/state"; echo 3 > "$CASE/acme.rc"
echo '⚠ The sync engine was paused on this computer (by you), so `hq sync now` was refused immediately.' > "$CASE/acme.err"
sync_now; code 3; has "acme: The sync engine was paused"; hasnt "Did not sync"
ok "a paused new sync gives hq's reason"

new_case old-cli; echo 5.345.374 > "$CASE/version"
sync_now; code 4; has "needs an update"; hasnt "npm"
! grep -q "^sync " "$CASE/calls" || fail "an old hq must not be asked to sync"
ok "an old hq is told to update, and never syncs"

new_case all-off; echo 3 > "$CASE/push.rc"
echo 'Cloud sync is off for every vault on this computer, so `hq sync push` was refused immediately.' > "$CASE/push.err"
sync_now; code 3; has "Sync is turned off on this computer"
ok "sync turned off is said plainly"

new_case one-off
printf '  Skipped:  acme (sync is off on this computer)\n' >> "$CASE/push.out"
sync_now; code 0; has "Left alone"; has "  - acme"
ok "a company turned off here is listed"

new_case busy; echo 1 > "$CASE/push.rc"
printf '  ✗ acme: Refusing to start "share": another HQ operation is already running\n' > "$CASE/push.out"
sync_now; code 0; has "did not"; has "Nothing failed"
ok "another running sync is not a failure"

new_case signed-out; echo 1 > "$CASE/push.rc"; : > "$CASE/push.out"
echo '✗ Push-all failed: Your HQ session expired during sync and could not be refreshed. Run `hq login`, then rerun the sync.' > "$CASE/push.err"
sync_now; code 2; has "/hq-login"
ok "an expired session asks for a sign-in"

new_case solo
sync_now --direction pull; code 0; has "not in a company yet"
! grep -q "^sync push" "$CASE/calls" || fail "--direction pull must not push"
ok "an account with no company is told so, and --direction is kept"

! grep -qE '^(npx|hq-sync-runner)|--package=@indigoai-us/hq-cloud' "$RUN" "$HQ_SRC/.claude/skills/hq-sync/SKILL.md" \
  || fail "the skill must not run the old sync program"
ok "the old sync program is never run directly"

echo ""
echo "PASS ($pass checks)"
