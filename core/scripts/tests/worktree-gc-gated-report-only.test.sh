#!/usr/bin/env bash
# hq-core: public
# worktree-gc.sh: an unattended --gated run never removes anything, even with
# --apply, while a manual --apply still removes a provably safe worktree.
#
# Fixture: a local HQ-root git repo with one linked worktree that is clean,
# merged into local main, old, unowned and unreferenced. No network.
set -euo pipefail

SRC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"   # .../core
GC="$SRC_ROOT/scripts/worktree-gc.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

export HOME="$TMP" GIT_TERMINAL_PROMPT=0
unset HQ_SESSION_TRANSCRIPT_DIRS HQ_WORKTREE_GC_DAYS
git config --global init.defaultBranch main
git config --global user.email "gc-test@example.com"
git config --global user.name "GC Test"
git config --global commit.gpgsign false

HQ="$TMP/hqroot"
mkdir -p "$HQ"
git -C "$HQ" init -q
echo root > "$HQ/README.md"
git -C "$HQ" add README.md
git -C "$HQ" commit -qm "hq root init"

WT="$HQ/workspace/worktrees/stale-merged"
mkdir -p "$HQ/workspace/worktrees"
git -C "$HQ" worktree add -q -b wt-stale "$WT" main
# Old: no creation stamp, so the directory mtime decides the age. Push the
# directory, its HEAD and its HEAD reflog well past the retention window and
# the 2h activity guard.
WT_GITDIR="$(git -C "$WT" rev-parse --path-format=absolute --git-dir)"
touch -t 202001010000 "$WT" "$WT_GITDIR/HEAD"
[ ! -f "$WT_GITDIR/logs/HEAD" ] || touch -t 202001010000 "$WT_GITDIR/logs/HEAD"

run_gc() { HQ_ROOT="$HQ" bash "$GC" "$@" 2>&1; }

echo "== --apply --gated is report-only"
out="$(run_gc --apply --gated)" || fail "gated run failed: $out"
[ -d "$WT" ] || fail "--apply --gated removed a worktree: $out"
git -C "$HQ" branch --list wt-stale | grep -q wt-stale || fail "--apply --gated deleted branch wt-stale"
printf '%s\n' "$out" | grep -q "DRY   would remove" || fail "--apply --gated did not report the candidate: $out"
printf '%s\n' "$out" | grep -q "report-only" || fail "--apply --gated did not say it is report-only: $out"
echo "PASS: an unattended --apply --gated run lists candidates and removes nothing"

echo "== the 24h gate still applies to the next gated run"
out="$(run_gc --apply --gated)" || fail "second gated run failed: $out"
printf '%s\n' "$out" | grep -q "skipped (gated" || fail "second gated run was not gated: $out"
[ -d "$WT" ] || fail "second gated run removed a worktree"
echo "PASS: the gate marker still caps gated runs"

echo "== manual --apply still removes"
out="$(run_gc --apply)" || fail "manual apply failed: $out"
[ ! -d "$WT" ] || fail "manual --apply did not remove the safe worktree: $out"
if git -C "$HQ" branch --list wt-stale | grep -q wt-stale; then fail "manual --apply did not delete merged branch wt-stale"; fi
printf '%s\n' "$out" | grep -q "GC    removed" || fail "manual --apply did not report the removal: $out"
echo "PASS: a manual --apply removes a provably safe worktree"

echo "worktree-gc-gated-report-only: ok"
