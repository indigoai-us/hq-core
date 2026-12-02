#!/usr/bin/env bash
# released-hash-guard.sh: fail a pull request that changes a file hq-cli pins
# by SHA-256, unless the new bytes hash to a pin that a published stable
# hq-cli already carries.
#
# Why: hq-cli registers and answers hooks only for file bytes it knows. When
# this repository changes a pinned file before a released hq-cli knows the new
# hash, every install that takes the new core while running the released CLI
# hits a hold (a PreToolUse hold, a Stop loop). native-pin-check.sh reads the
# pins from hq-cli main and accepts a "Native-pin: pending" line; this check
# reads what is published on npm and accepts no acknowledgement.
#
# Input: --released, a directory written by fetch-released-hq-cli-pins.sh
# (files version, hashes and paths).
#
# A changed file is pinned when either holds:
#   - the released package names its path (the `paths` list), or
#   - its bytes at --base hash to a released pin (catches pins the engine
#     binary holds by hash, whose path is not a string the JS names).
#
# For each pinned file the pull request changes:
#   - new bytes whose SHA-256 is a released pin: pass;
#   - new bytes unchanged from --base (mode-only change): pass;
#   - new bytes with any other SHA-256: fail;
#   - the file deleted, and the released package names the path: fail. The
#     released CLI still looks for it, and nothing here can tell whether it
#     accepts the file missing. Land the hq-cli release that stops naming it
#     first;
#   - the file deleted, and the released package marks the path as accepted
#     missing (the fetch's missing-allowed list): pass, with a notice;
#   - the file deleted, pinned by hash only: pass, with a notice.
# A file added at a path the released package names is checked like a change.
# Unpinned files never fail. Any git read that fails is an input error.
#
# --base is the branch the pull request merges into as it is now and --head
# is the merge result (in Actions, the pull_request merge commit and its first
# parent), as in native-pin-check.sh.
#
# Usage:
#   released-hash-guard.sh --repo DIR --base COMMIT --head COMMIT --released DIR
#
# Exit 0: no pinned file changed to an unreleased hash.
# Exit 1: at least one did.
# Exit 2: usage or input error.
set -euo pipefail

REPO=""
BASE=""
HEAD=""
RELEASED=""

usage() {
  printf 'usage: %s --repo DIR --base COMMIT --head COMMIT --released DIR\n' "${0##*/}" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || usage; REPO="$2"; shift 2 ;;
    --base) [ "$#" -ge 2 ] || usage; BASE="$2"; shift 2 ;;
    --head) [ "$#" -ge 2 ] || usage; HEAD="$2"; shift 2 ;;
    --released) [ "$#" -ge 2 ] || usage; RELEASED="$2"; shift 2 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; usage ;;
  esac
done
[ -n "$REPO" ] && [ -n "$BASE" ] && [ -n "$HEAD" ] && [ -n "$RELEASED" ] || usage

annotate() {
  # annotate LEVEL MESSAGE [FILE]
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    printf '::%s title=released-hash-guard%s::%s\n' "$1" "${3:+,file=$3}" "$2" >&2
  else
    printf 'released-hash-guard: %s: %s\n' "$1" "$2" >&2
  fi
}
fail_input() { annotate error "$1"; exit 2; }

for f in version hashes paths; do
  [ -f "$RELEASED/$f" ] || fail_input "no $f under $RELEASED; run fetch-released-hq-cli-pins.sh first"
done
VERSION="$(head -1 "$RELEASED/version")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail_input "$RELEASED/version is not a stable version"
[ -s "$RELEASED/hashes" ] || fail_input "$RELEASED/hashes is empty"
[ -s "$RELEASED/paths" ] || fail_input "$RELEASED/paths is empty"
if grep -vqE '^[0-9a-f]{64}$' "$RELEASED/hashes"; then
  fail_input "$RELEASED/hashes holds a line that is not a SHA-256"
fi

BASE_SHA="$(git -C "$REPO" rev-parse --verify --quiet "$BASE^{commit}")" || fail_input "base $BASE is not a commit in $REPO"
HEAD_SHA="$(git -C "$REPO" rev-parse --verify --quiet "$HEAD^{commit}")" || fail_input "head $HEAD is not a commit in $REPO"

if command -v sha256sum >/dev/null 2>&1; then
  hash_file() { sha256sum < "$1" | awk '{print $1}'; }
elif command -v shasum >/dev/null 2>&1; then
  hash_file() { shasum -a 256 < "$1" | awk '{print $1}'; }
else
  fail_input "neither sha256sum nor shasum is installed"
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/released-hash-guard.XXXXXX")"
trap 'rm -rf "$work"' EXIT

is_released() { grep -qxF "$1" "$RELEASED/hashes"; }
is_named() { grep -qxF "$1" "$RELEASED/paths"; }
# A fetch from before missing-allowed existed has no such file: nothing is
# accepted as missing then.
is_missing_allowed() { [ -f "$RELEASED/missing-allowed" ] && grep -qxF "$1" "$RELEASED/missing-allowed"; }

entry_type() {
  local out
  out="$(git -C "$REPO" ls-tree -z "$1" -- ":(literal)$2" | tr '\0' '\n')" \
    || fail_input "cannot list $2 at $1"
  [ -n "$out" ] || return 0
  printf '%s' "$out" | awk '{print $2; exit}'
}

blob_hash() {
  git -C "$REPO" cat-file blob "$1:$2" > "$work/blob" 2>"$work/blob.err" \
    || fail_input "cannot read $2 at $1: $(head -1 "$work/blob.err")"
  hash_file "$work/blob"
}

git -C "$REPO" diff --no-renames --no-ext-diff --no-textconv --name-status -z "$BASE_SHA" "$HEAD_SHA" > "$work/changes" \
  || fail_input "git diff $BASE..$HEAD failed"
git -C "$REPO" diff --no-renames --no-ext-diff --no-textconv --numstat "$BASE_SHA" "$HEAD_SHA" > /dev/null 2>"$work/prefetch.err" \
  || fail_input "cannot read the changed files: $(head -1 "$work/prefetch.err")"

failed=0
checked=0
while IFS= read -r -d '' status; do
  IFS= read -r -d '' path || fail_input "malformed git diff output"
  base_type="$(entry_type "$BASE_SHA" "$path")"
  head_type="$(entry_type "$HEAD_SHA" "$path")"
  old=""
  [ "$base_type" = "blob" ] && old="$(blob_hash "$BASE_SHA" "$path")"
  named=0
  is_named "$path" && named=1
  pinned_by_hash=0
  [ -n "$old" ] && is_released "$old" && pinned_by_hash=1
  [ "$named" -eq 1 ] || [ "$pinned_by_hash" -eq 1 ] || continue
  checked=$((checked + 1))
  if [ "$head_type" = "blob" ]; then
    new="$(blob_hash "$HEAD_SHA" "$path")"
    if [ "$new" = "$old" ]; then
      printf 'released-hash-guard: %s: bytes unchanged (%s)\n' "$path" "${status:0:1}"
      continue
    fi
    if is_released "$new"; then
      printf 'released-hash-guard: %s: new sha256 %s is pinned by released hq-cli %s\n' "$path" "$new" "$VERSION"
      continue
    fi
    failed=$((failed + 1))
    annotate error "$path changes to sha256 $new, which released hq-cli $VERSION does not pin. Land the hq-cli release that carries this hash first." "$path"
  elif [ -n "$old" ] || [ "$status" = "D" ]; then
    if [ "$named" -eq 1 ] && is_missing_allowed "$path"; then
      annotate notice "$path is deleted; released hq-cli $VERSION accepts it missing, so the deletion is allowed." "$path"
    elif [ "$named" -eq 1 ]; then
      failed=$((failed + 1))
      annotate error "$path is deleted, and released hq-cli $VERSION still names it. Land the hq-cli release that stops naming this file (or accepts it missing) first." "$path"
    else
      annotate notice "$path is deleted; released hq-cli $VERSION pins its old bytes by hash only and does not name the path, so the deletion is allowed." "$path"
    fi
  else
    # A blob replaced by a directory or submodule at a named path.
    failed=$((failed + 1))
    annotate error "$path is no longer a file, and released hq-cli $VERSION names it. Land the hq-cli release that stops naming this file first." "$path"
  fi
done < "$work/changes"

if [ "$failed" -gt 0 ]; then
  printf 'released-hash-guard: %s pinned file(s) change to bytes released hq-cli %s does not know (%s..%s)\n' \
    "$failed" "$VERSION" "${BASE_SHA:0:12}" "${HEAD_SHA:0:12}" >&2
  exit 1
fi
printf 'released-hash-guard: %s pinned file(s) checked against released hq-cli %s; none changes to an unreleased hash (%s..%s)\n' \
  "$checked" "$VERSION" "${BASE_SHA:0:12}" "${HEAD_SHA:0:12}"
