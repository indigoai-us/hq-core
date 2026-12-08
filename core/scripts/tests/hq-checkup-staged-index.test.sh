#!/usr/bin/env bash
# hq-core: public
# Regression test (feedback 4536b55b): hq-checkup spots files left staged in
# the HQ git index by an old normalize-eol-lf.sh run and unstages them only
# when every staged entry differs from HEAD by line endings alone. It never
# changes the files on disk, reports instead of acting when a staged entry
# holds a real change, and changes nothing under --check. Runs hq-checkup
# against a synthetic HQ git root with a stub hq so nothing real runs.
set -euo pipefail
ROOT="${HQ_TEST_ROOT:-$(git rev-parse --show-toplevel)}"
CHECKUP="$ROOT/.claude/skills/hq-checkup/hq-checkup.sh"
FX="$(mktemp -d)"; trap 'rm -rf "$FX"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$FX/home" "$FX/bin"
cat > "$FX/bin/hq" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "--version" ] && { echo "9.9.9"; exit 0; }
exit 1
EOF
chmod +x "$FX/bin/hq"
GIT_BIN_DIR="$(dirname "$(command -v git)")"

# make_root <dir>: HQ git root whose committed files store CRLF, then
# `git add --renormalize .` on the real index (what the old script left).
make_root() {
  local r="$1" i
  mkdir -p "$r/core"
  git -C "$r" init -q
  git -C "$r" config user.email "test@example.com"
  git -C "$r" config user.name "test"
  git -C "$r" config core.autocrlf false
  echo "version: 1" > "$r/core/core.yaml"
  for i in 1 2 3 4 5; do printf 'line %s\r\nmore\r\n' "$i" > "$r/core/f$i.md"; done
  git -C "$r" add -A
  git -C "$r" commit -q -m "crlf blobs"
  printf '* text=auto eol=lf\n' > "$r/.gitattributes"
  git -C "$r" add .gitattributes
  git -C "$r" commit -q -m "eol=lf"
  git -C "$r" add --renormalize .
}

disk_sum() { (cd "$1" && find core -type f -exec shasum {} + | sort | shasum); }

run_checkup() { # root mode-flag...
  local r="$1"; shift
  env -i PATH="$FX/bin:$GIT_BIN_DIR:/usr/bin:/bin" HOME="$FX/home" TMPDIR="$FX" \
    CLAUDE_PROJECT_DIR="$r" HQ_CHECKUP_STAGED_MIN=3 HQ_CHECKUP_UNAME=Linux \
    bash "$CHECKUP" --quick --json "$@" 2>/dev/null || true
}

items() { # json status -> headlines with that status
  python3 -c '
import json, sys
for item in json.load(open(sys.argv[1]))["items"]:
    if item["status"] == sys.argv[2]:
        print(item["headline"] + " | " + item["action"])
' "$1" "$2"
}

echo "[1] line-ending-only staged set is unstaged; files on disk unchanged"
R1="$FX/r1"; make_root "$R1"
[ "$(git -C "$R1" diff --cached --name-only | grep -c .)" -ge 3 ] || fail "fixture did not stage the renormalized files"
before="$(disk_sum "$R1")"
run_checkup "$R1" > "$FX/out1.json"
git -C "$R1" diff --cached --quiet || fail "staged files were not unstaged: $(cat "$FX/out1.json")"
[ "$(disk_sum "$R1")" = "$before" ] || fail "checkup changed files on disk"
items "$FX/out1.json" FIXED | grep -q '^Unstaged 5 files left staged by an old line-ending update' \
  || fail "unstage not reported: $(cat "$FX/out1.json")"

echo "[2] --check reports and changes nothing"
R2="$FX/r2"; make_root "$R2"
staged_before="$(git -C "$R2" diff --cached --name-only)"
run_checkup "$R2" --check > "$FX/out2.json"
[ "$(git -C "$R2" diff --cached --name-only)" = "$staged_before" ] || fail "--check changed the index"
items "$FX/out2.json" YOU | grep -q 'left staged by an old line-ending update' \
  || fail "--check did not report the staged set: $(cat "$FX/out2.json")"

echo "[3] a staged real change is reported, never unstaged"
R3="$FX/r3"; make_root "$R3"
printf 'line 1\nreal edit\n' > "$R3/core/f1.md"
git -C "$R3" add core/f1.md
staged_before="$(git -C "$R3" diff --cached --raw)"
before="$(disk_sum "$R3")"
run_checkup "$R3" > "$FX/out3.json"
[ "$(git -C "$R3" diff --cached --raw)" = "$staged_before" ] || fail "checkup unstaged a set that holds a real change"
[ "$(disk_sum "$R3")" = "$before" ] || fail "checkup changed files on disk"
items "$FX/out3.json" YOU | grep -q 'some hold real changes' \
  || fail "real change not reported: $(cat "$FX/out3.json")"

echo "[4] a staged new file counts as a real change"
R4="$FX/r4"; make_root "$R4"
echo "new" > "$R4/core/new.md"
git -C "$R4" add core/new.md
run_checkup "$R4" > "$FX/out4.json"
git -C "$R4" diff --cached --name-only | grep -qx core/new.md || fail "checkup unstaged a staged new file"
items "$FX/out4.json" YOU | grep -q 'some hold real changes' || fail "new file not reported: $(cat "$FX/out4.json")"

echo "[5] a git operation in progress is reported, index untouched"
R5="$FX/r5"; make_root "$R5"
: > "$R5/.git/index.lock"
staged_before="$(git -C "$R5" diff --cached --name-only)"
run_checkup "$R5" > "$FX/out5.json"
rm -f "$R5/.git/index.lock"
[ "$(git -C "$R5" diff --cached --name-only)" = "$staged_before" ] || fail "checkup touched the index during a git operation"
items "$FX/out5.json" YOU | grep -q 'while a git operation is in progress' || fail "busy git not reported: $(cat "$FX/out5.json")"

echo "[6] below the threshold nothing is said"
R6="$FX/r6"; make_root "$R6"
git -C "$R6" reset -q
git -C "$R6" add --renormalize core/f1.md
run_checkup "$R6" > "$FX/out6.json"
git -C "$R6" diff --cached --name-only | grep -qx core/f1.md || fail "checkup unstaged a set below the threshold"
grep -q 'staged' "$FX/out6.json" && fail "checkup reported a staged set below the threshold"

echo "PASS: hq-checkup unstages a leftover line-ending-only index and reports anything else"
