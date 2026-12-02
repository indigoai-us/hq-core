#!/usr/bin/env bash
# ci_gate_full_run_reason forces a full run for a failed diff, an empty diff,
# workflow / composite action / CI script changes, lockfiles and unknown
# top-level paths, and lets the path gate decide for ordinary known paths.
# The shared detectors (macOS shell smoke, and the provider-adapter contract)
# must follow it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=core/scripts/ci/ci-gate-lib.sh
source "$ROOT/core/scripts/ci/ci-gate-lib.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"
git init -q "$repo"
git -C "$repo" config user.email ci
git -C "$repo" config user.name ci
git -C "$repo" config commit.gpgsign false
mkdir -p "$repo/docs"
echo base > "$repo/docs/a.md"
git -C "$repo" add -A
git -C "$repo" commit -qm base
base="$(git -C "$repo" rev-parse HEAD)"

fail() { echo "FAIL: $*" >&2; exit 1; }

# commit_change PATH: on a fresh branch from base, add PATH and print the head.
commit_change() {
  local path="$1"
  git -C "$repo" checkout -q --detach "$base"
  mkdir -p "$repo/$(dirname "$path")"
  echo "change" > "$repo/$path"
  git -C "$repo" add -A
  git -C "$repo" commit -qm "change $path"
  git -C "$repo" rev-parse HEAD
}

expect_full() {
  local label="$1"; shift
  local reason
  reason="$(ci_gate_full_run_reason "$repo" "$@")" || fail "$label: expected a full run"
  [[ -n "$reason" ]] || fail "$label: full run gave no reason"
  echo "PASS: $label -> full run ($reason)"
}

expect_gate() {
  local label="$1"; shift
  if reason="$(ci_gate_full_run_reason "$repo" "$@")"; then
    fail "$label: expected the path gate to decide, got full run ($reason)"
  fi
  echo "PASS: $label -> path gate decides"
}

expect_full "empty diff" "$base" "$base"
expect_full "missing base" "0000000000000000000000000000000000000000" "$base"
expect_full "unknown revision" "no-such-ref" "$base"

for path in \
  .github/workflows/pr-checks.yml \
  .github/actions/hq-cli-cache/action.yml \
  core/scripts/ci/should-run-macos-shell-smoke.sh \
  core/scripts/ci/ci-gate-lib.sh \
  package-lock.json \
  core/workers/public/qa-tester/bun.lock \
  core/packages/x/pnpm-lock.yaml \
  core/workers/public/x/yarn.lock \
  core/x/Cargo.lock \
  tools/new-top-level.sh \
  brand-new-dir/file.txt; do
  head="$(commit_change "$path")"
  expect_full "$path (two-dot)" "$base" "$head"
  expect_full "$path (three-dot)" "$base...$head"
done

for path in docs/b.md core/policies/x.md .claude/skills/x/SKILL.md README.md; do
  head="$(commit_change "$path")"
  expect_gate "$path" "$base" "$head"
done

# The detectors follow the helper: a docs-only change still lets them skip,
# and a workflow change makes each of them run.
docs_head="$(commit_change docs/c.md)"
wf_head="$(commit_change .github/workflows/x.yml)"
macos="$ROOT/core/scripts/ci/should-run-macos-shell-smoke.sh"
adapter="$ROOT/core/scripts/ci/should-run-provider-adapter-contract.sh"
[[ "$(bash "$macos" "$base" "$docs_head" "$repo" pull_request 2>/dev/null)" == "run=false" ]] \
  || fail "macOS detector must skip a docs-only change"
[[ "$(bash "$macos" "$base" "$wf_head" "$repo" pull_request 2>/dev/null)" == "run=true" ]] \
  || fail "macOS detector must run on a workflow change"
[[ "$(bash "$macos" "$base" "$base" "$repo" pull_request 2>/dev/null)" == "run=true" ]] \
  || fail "macOS detector must run on an empty diff"
[[ "$(bash "$adapter" "$base" "$docs_head" "$repo" 2>/dev/null)" == "run=false" ]] \
  || fail "provider-adapter detector must skip a docs-only change"
[[ "$(bash "$adapter" "$base" "$wf_head" "$repo" 2>/dev/null)" == "run=true" ]] \
  || fail "provider-adapter detector must run on a workflow change"
[[ "$(bash "$adapter" "$base" "$base" "$repo" 2>/dev/null)" == "run=true" ]] \
  || fail "provider-adapter detector must run on an empty diff"
echo "PASS: detectors follow the shared fail-open rules"

echo "ALL PASS: ci-gate-full-run"
