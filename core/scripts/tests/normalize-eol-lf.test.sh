#!/usr/bin/env bash
# normalize-eol-lf.test.sh — smoke tests for core/scripts/normalize-eol-lf.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT="$ROOT/core/scripts/normalize-eol-lf.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok - $*"; }

[ -f "$SCRIPT" ] || fail "script missing: $SCRIPT"

# --- not a git root ---
mkdir -p "$TMP/notgit/core"
echo "version: 1" >"$TMP/notgit/core/core.yaml"
if bash "$SCRIPT" "$TMP/notgit" >/dev/null 2>&1; then
  fail "expected exit 1 for non-git path"
fi
pass "rejects non-git path"

# --- synthetic HQ git root with CRLF worktree ---
HQ="$TMP/hq"
mkdir -p "$HQ/core"
cd "$HQ"
git init -q
git config user.email "test@example.com"
git config user.name "test"
git config core.autocrlf false

cat >.gitattributes <<'EOF'
* text=auto eol=lf
EOF
echo "version: 1" >core/core.yaml
printf 'hello\nworld\n' >core/sample.md
git add -A
git commit -q -m "init lf"

# Materialize CRLF on disk without dirtying git status (simulate Windows).
# Write CRLF then refresh index assumption: with eol=lf, status stays clean
# if we only change line endings that git normalizes away... Actually with
# eol=lf, working tree CRLF may still show as modified depending on git
# version. Force: checkout LF, then overwrite file with CRLF using printf
# and use update-index --assume-unchanged? Simpler: just run script on clean
# LF tree and assert exit 0 + content still LF.
bash "$SCRIPT" "$HQ" >/dev/null || fail "expected exit 0 on clean LF tree"
# shellcheck disable=SC2016
case "$(od -An -tx1 core/sample.md | tr -d ' \n')" in
  *0d0a*) fail "LF tree unexpectedly contains CRLF after normalize" ;;
esac
pass "clean LF tree succeeds"

# Dirty tree refused
echo dirty >>core/sample.md
if bash "$SCRIPT" "$HQ" >/dev/null 2>&1; then
  fail "expected exit 2 for dirty tree"
fi
code=0
bash "$SCRIPT" "$HQ" >/dev/null 2>&1 || code=$?
[ "$code" = "2" ] || fail "expected exit 2, got $code"
pass "dirty tree exits 2"

# CRLF rewrite path: reset clean, put CRLF on disk via checkout-index after
# temporarily disabling eol (simulate pre-attributes worktree).
git -C "$HQ" checkout -- core/sample.md
printf 'hello\r\nworld\r\n' >"$HQ/core/sample.md"
# Touch index to match content hash of LF so status is clean? Hard on all gits.
# Instead verify script can run when we commit CRLF then set attributes...
# Minimal: after writing CRLF, if status dirty, stash is not our job — script
# must exit 2. If status clean (git normalizes), run and check LF.
if git -C "$HQ" diff --quiet -- core/sample.md 2>/dev/null; then
  bash "$SCRIPT" "$HQ" >/dev/null || fail "normalize failed on CRLF worktree"
  if grep -q $'\r' "$HQ/core/sample.md" 2>/dev/null; then
    # Some greps; use od
    case "$(od -An -tx1 "$HQ/core/sample.md" | tr -d ' \n')" in
      *0d0a*) fail "CRLF remained after normalize" ;;
    esac
  fi
  pass "CRLF worktree rewritten to LF (status was clean)"
else
  # Status dirty with CRLF — script correctly refuses
  code=0
  bash "$SCRIPT" "$HQ" >/dev/null 2>&1 || code=$?
  [ "$code" = "2" ] || fail "expected exit 2 when CRLF dirties status, got $code"
  pass "CRLF dirty status exits 2 (caller must clean first)"
fi

# Regression (feedback 4536b55b): when committed blobs still store CRLF, the
# script exits 2 and must leave the real index exactly as it was. An earlier
# version ran `git add --renormalize .` on the real index first, so exit 2
# left every renormalized file staged and autosave stopped committing them.
HQ2="$TMP/hq-crlf-blobs"
mkdir -p "$HQ2/core"
git -C "$HQ2" init -q
git -C "$HQ2" config user.email "test@example.com"
git -C "$HQ2" config user.name "test"
git -C "$HQ2" config core.autocrlf false
echo "version: 1" >"$HQ2/core/core.yaml"
printf 'one\r\ntwo\r\n' >"$HQ2/core/a.md"
printf 'three\r\nfour\r\n' >"$HQ2/core/b.md"
git -C "$HQ2" add -A
git -C "$HQ2" commit -q -m "crlf blobs, no attributes"
printf '* text=auto eol=lf\n' >"$HQ2/.gitattributes"
git -C "$HQ2" add .gitattributes
git -C "$HQ2" commit -q -m "add eol=lf"
# Precondition: status is clean, so the script reaches the renormalize step.
git -C "$HQ2" diff --quiet && git -C "$HQ2" diff --cached --quiet \
  || fail "fixture precondition: CRLF-blob tree should report a clean status"
index_before="$(git -C "$HQ2" ls-files -s | shasum | cut -d' ' -f1)"
code=0
bash "$SCRIPT" "$HQ2" >/dev/null 2>&1 || code=$?
[ "$code" = "2" ] || fail "expected exit 2 when committed blobs store CRLF, got $code"
git -C "$HQ2" diff --cached --quiet || fail "exit 2 left files staged in the real index: $(git -C "$HQ2" diff --cached --name-only | tr '\n' ' ')"
index_after="$(git -C "$HQ2" ls-files -s | shasum | cut -d' ' -f1)"
[ "$index_before" = "$index_after" ] || fail "real index entries changed on exit 2"
leftover="$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'normalize-eol-lf-index.*' -newer "$HQ2/.gitattributes" 2>/dev/null | head -1)"
[ -z "$leftover" ] || fail "temporary index left behind: $leftover"
pass "CRLF blobs exit 2 without staging anything in the real index"

echo "ALL PASS"
