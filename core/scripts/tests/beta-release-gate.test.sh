#!/usr/bin/env bash
# Tests for core/scripts/ci/beta-release-gate.sh. Builds a throwaway git
# repository with a "stable" commit and candidate beta commits, and a released
# pin directory as fetch-released-hq-cli-pins.sh writes it, then checks which
# candidates the gate lets through.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE="$SCRIPT_DIR/../ci/beta-release-gate.sh"
[ -f "$GATE" ] || { echo "FAIL: missing $GATE" >&2; exit 1; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/beta-release-gate-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
unset GITHUB_ACTIONS
# Keep the fixture repository independent of the host's git configuration.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

if command -v sha256sum >/dev/null 2>&1; then
  sha() { sha256sum "$1" | awk '{print $1}'; }
else
  sha() { shasum -a 256 "$1" | awk '{print $1}'; }
fi
text_sha() { printf '%b' "$1" > "$tmp/text"; sha "$tmp/text"; }

pass=0
failures=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
not_ok() { failures=$((failures + 1)); printf 'not ok - %s\n' "$1"; }

GUARD_V1='#!/bin/bash\necho guard v1\n'   # in the stable release, released
GUARD_V2='#!/bin/bash\necho guard v2\n'   # released
GUARD_V3='#!/bin/bash\necho guard v3\n'   # not released

repo="$tmp/repo"
git init -q "$repo"
git -C "$repo" config user.email test@example.invalid
git -C "$repo" config user.name test
git -C "$repo" config commit.gpgsign false

# commit_tree FLOOR GUARD_TEXT|-: write the tree and commit it; prints the sha.
commit_tree() {
  local floor="$1" guard="$2"
  mkdir -p "$repo/core" "$repo/.claude/hooks"
  printf 'hqVersion: "1.0.0"\nrequiresHqCli: "%s"\n' "$floor" > "$repo/core/core.yaml"
  if [ "$guard" = "-" ]; then
    rm -f "$repo/.claude/hooks/guard.sh"
  else
    printf '%b' "$guard" > "$repo/.claude/hooks/guard.sh"
  fi
  printf 'unpinned %s\n' "$RANDOM$RANDOM" > "$repo/notes.txt"
  git -C "$repo" add -A
  git -C "$repo" commit -q -m "tree $floor"
  git -C "$repo" rev-parse HEAD
}

stable="$(commit_tree '>=1.0.0' "$GUARD_V1")"

released="$tmp/released"
mkdir -p "$released"
printf '1.2.0\n' > "$released/version"
{ text_sha "$GUARD_V1"; text_sha "$GUARD_V2"; } | sort > "$released/hashes"
printf '.claude/hooks/guard.sh\n' > "$released/paths"

# expect NAME WANT_RC HEAD [RELEASED] [STABLE]
expect() {
  local name="$1" want="$2" head="$3" rel="${4:-$released}" base="${5:-$stable}" rc
  set +e
  bash "$GATE" --repo "$repo" --stable "$base" --head "$head" --released "$rel" >"$tmp/out" 2>&1
  rc=$?
  set -e
  if [ "$rc" = "$want" ]; then
    ok "$name (exit $rc)"
  else
    not_ok "$name: want exit $want, got $rc"
    sed 's/^/    /' "$tmp/out"
  fi
}

# Allowed betas.
same="$(commit_tree '>=1.0.0' "$GUARD_V1")"
expect "an unpinned-only change from the stable release may be tagged" 0 "$same"
released_change="$(commit_tree '>=1.0.0' "$GUARD_V2")"
expect "a pinned file changed to a released hash may be tagged" 0 "$released_change"
floor_equal="$(commit_tree '>=1.2.0' "$GUARD_V1")"
expect "requiresHqCli equal to the published version may be tagged" 0 "$floor_equal"

# Blocked betas.
unreleased_change="$(commit_tree '>=1.0.0' "$GUARD_V3")"
expect "a pinned file changed to an unreleased hash blocks the beta" 1 "$unreleased_change"
grep -q 'does not pin' "$tmp/out" && ok "the block names the unreleased pin" || not_ok "the block names the unreleased pin"
deleted="$(commit_tree '>=1.0.0' -)"
expect "deleting a file the released hq-cli names blocks the beta" 1 "$deleted"
accepts_missing="$tmp/released-accepts-missing"
cp -R "$released" "$accepts_missing"
printf '.claude/hooks/guard.sh\n' > "$accepts_missing/missing-allowed"
expect "deleting a file the released hq-cli accepts missing may be tagged" 0 "$deleted" "$accepts_missing"
floor_above="$(commit_tree '>=1.3.0' "$GUARD_V1")"
expect "requiresHqCli above the published version blocks the beta" 1 "$floor_above"
grep -q 'above the published hq-cli 1.2.0' "$tmp/out" && ok "the block names the floor" || not_ok "the block names the floor"
floor_numeric="$(commit_tree '>=1.10.0' "$GUARD_V1")"
expect "the floor compares numerically (1.10.0 is above 1.2.0)" 1 "$floor_numeric"
both="$(commit_tree '>=1.3.0' "$GUARD_V3")"
expect "a floor and a pin problem together block the beta" 1 "$both"

# A later released change on top of an unreleased one still compares with the
# stable release, so a beta cannot launder an unreleased hash by moving on.
back_to_released="$(commit_tree '>=1.0.0' "$GUARD_V2")"
expect "the comparison base is the stable release, not the previous beta" 0 "$back_to_released"

# Input errors fail closed (exit 2).
bad_floor="$(commit_tree '1.0.0' "$GUARD_V1")"
expect "a requiresHqCli without >= is an input error" 2 "$bad_floor"
no_version="$tmp/released-no-version"
mkdir -p "$no_version"
cp "$released/hashes" "$released/paths" "$no_version/"
expect "a released directory with no version is an input error" 2 "$same" "$no_version"
pre="$tmp/released-prerelease"
mkdir -p "$pre"
cp "$released/hashes" "$released/paths" "$pre/"
printf '1.3.0-beta.1\n' > "$pre/version"
expect "a prerelease released version is an input error" 2 "$same" "$pre"
expect "a stable commit missing from the repository is an input error" 2 "$same" "$released" "0000000000000000000000000000000000000000"
expect "a head commit missing from the repository is an input error" 2 "1111111111111111111111111111111111111111"
set +e
bash "$GATE" --repo "$repo" --stable "$stable" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" = 2 ] && ok "missing arguments are a usage error (exit 2)" || not_ok "missing arguments: want exit 2, got $rc"

printf '\n%s passed, %s failed\n' "$pass" "$failures"
[ "$failures" -eq 0 ]
