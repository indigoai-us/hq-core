#!/usr/bin/env bash
# core/scripts/ci/run-tests-parallel.sh: scripts run concurrently within the
# -j bound, each log prints whole under its own label with its exit code, any
# failure fails the run, each script gets a private HOME, sh: runs under sh,
# the per-script timeout is enforced, and a missing script is refused.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SOURCE_RUNNER="$ROOT/core/scripts/ci/run-tests-parallel.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/run-tests-parallel-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }

REPO="$TMP/repo"
SIG="$TMP/signals"
mkdir -p "$REPO/core/scripts/ci" "$REPO/t" "$SIG/running"
git -C "$REPO" init -q
cp "$SOURCE_RUNNER" "$REPO/core/scripts/ci/run-tests-parallel.sh"
export RTP_SIG="$SIG" RTP_OUTER_HOME="$HOME"

# Two scripts that each wait for the other to start: they only finish when
# the runner has both running at once.
cat > "$REPO/t/pair-a.test.sh" <<'EOF'
set -eu
: > "$RTP_SIG/a.started"
n=0
while [ ! -f "$RTP_SIG/b.started" ]; do
  [ "$n" -lt 300 ] || { echo 'pair-a: sibling never started' >&2; exit 31; }
  n=$((n + 1)); sleep 0.01
done
echo PAIR_A_DONE
EOF
cat > "$REPO/t/pair-b.test.sh" <<'EOF'
set -eu
: > "$RTP_SIG/b.started"
n=0
while [ ! -f "$RTP_SIG/a.started" ]; do
  [ "$n" -lt 300 ] || { echo 'pair-b: sibling never started' >&2; exit 32; }
  n=$((n + 1)); sleep 0.01
done
echo PAIR_B_DONE
EOF
# Private HOME: empty at start, not the caller's, and not shared.
cat > "$REPO/t/home.test.sh" <<'EOF'
set -eu
[ "$HOME" != "$RTP_OUTER_HOME" ] || { echo "HOME is the caller's" >&2; exit 41; }
[ -d "$HOME" ] || { echo 'HOME missing' >&2; exit 42; }
[ -z "$(ls -A "$HOME")" ] || { echo 'HOME not empty' >&2; exit 43; }
printf '%s\n' "$HOME" >> "$RTP_SIG/homes"
: > "$HOME/marker"
echo HOME_OK
EOF
cp "$REPO/t/home.test.sh" "$REPO/t/home2.test.sh"
cat > "$REPO/t/fails.test.sh" <<'EOF'
echo 'FAILS_LOG_LINE'
echo 'FAILS_STDERR_LINE' >&2
exit 3
EOF
# Under sh, BASH_VERSION is unset (dash on Linux; bash-as-sh on macOS still
# sets it, so the script reports what it saw and the assert accepts either
# when sh is bash).
cat > "$REPO/t/posix.test.sh" <<'EOF'
echo "POSIX_RAN bash=${BASH_VERSION:-none} posix=$(set -o | grep -c '^posix *on' || true)"
EOF

out="$TMP/out1"
rc=0
( cd "$REPO" && RTP_OUTER_HOME="$HOME" bash core/scripts/ci/run-tests-parallel.sh -j 2 \
    t/pair-a.test.sh t/pair-b.test.sh t/fails.test.sh t/home.test.sh t/home2.test.sh sh:t/posix.test.sh ) \
  > "$out" 2>&1 || rc=$?
[ "$rc" = 1 ] || { cat "$out" >&2; fail "a failing script must fail the run with 1, got $rc"; }
grep -q '^===== t/pair-a.test.sh (exit 0, ' "$out" || { cat "$out" >&2; fail "pair-a label/exit missing"; }
grep -q '^===== t/pair-b.test.sh (exit 0, ' "$out" || fail "pair-b label/exit missing"
grep -q PAIR_B_DONE "$out" || fail "pair-b never finished"
grep -q PAIR_A_DONE "$out" || fail "paired scripts did not both run concurrently"
pass "scripts run concurrently"
grep -q '^===== t/fails.test.sh (exit 3, ' "$out" || fail "failing script's own exit code was not kept"
grep -q FAILS_STDERR_LINE "$out" || fail "failing script stderr not printed"
grep -q FAILS_LOG_LINE "$out" || fail "failing script's stdout/stderr not printed"
pass "a failing script keeps its exit code and full log, and fails the run"
for h in home home2; do
  grep -q "^===== t/$h.test.sh (exit 0, " "$out" || { cat "$out" >&2; fail "private HOME checks failed in $h"; }
done
[ "$(grep -c HOME_OK "$out")" = 2 ] || fail "both HOME scripts must report HOME_OK"
[ "$(sort -u "$SIG/homes" | wc -l | tr -d ' ')" = 2 ] || fail "two scripts shared one HOME: $(cat "$SIG/homes")"
pass "each script gets its own empty HOME"
grep -q '^===== t/posix.test.sh (exit 0, ' "$out" || fail "sh: script label missing"
if [ "$(sh -c 'echo ${BASH_VERSION:-none}')" = none ]; then
  grep -q 'POSIX_RAN bash=none' "$out" || fail "sh: prefix did not run the script under sh"
else
  grep -q 'POSIX_RAN' "$out" || fail "sh: prefix script did not run"
fi
pass "sh: prefix runs the script under sh"
# Labels print in the order given, then a summary with every script.
order="$(grep '^===== t/' "$out" | sed 's/^===== \(t\/[^ ]*\).*/\1/' | tr '\n' ' ')"
[ "$order" = "t/pair-a.test.sh t/pair-b.test.sh t/fails.test.sh t/home.test.sh t/home2.test.sh t/posix.test.sh " ] \
  || fail "logs not printed in the order given: $order"
grep -q '^FAIL .*t/fails.test.sh$' "$out" || fail "summary does not list the failure"
grep -q '^ok .*t/pair-a.test.sh$' "$out" || fail "summary does not list a pass"
pass "logs print in the order given with a summary"

# Concurrency never exceeds -j.
for n in 1 2 3 4 5; do
  cat > "$REPO/t/slot$n.test.sh" <<'EOF'
set -eu
: > "$RTP_SIG/running/$$"
c=$(ls "$RTP_SIG/running" | wc -l | tr -d ' ')
echo "$c" >> "$RTP_SIG/concurrency"
sleep 0.2
rm -f "$RTP_SIG/running/$$"
EOF
done
( cd "$REPO" && bash core/scripts/ci/run-tests-parallel.sh -j 2 \
    t/slot1.test.sh t/slot2.test.sh t/slot3.test.sh t/slot4.test.sh t/slot5.test.sh ) > "$TMP/out2" 2>&1 \
  || { cat "$TMP/out2" >&2; fail "slot scripts failed"; }
max="$(sort -n "$SIG/concurrency" | tail -1)"
[ "$max" -le 2 ] || fail "saw $max scripts running at once with -j 2"
[ "$(wc -l < "$SIG/concurrency" | tr -d ' ')" = 5 ] || fail "not every slot script ran"
pass "no more than -j scripts run at once (max seen $max)"

# Per-script timeout.
if command -v timeout >/dev/null 2>&1; then
  printf 'sleep 30\n' > "$REPO/t/hang.test.sh"
  rc=0
  ( cd "$REPO" && bash core/scripts/ci/run-tests-parallel.sh -j 2 -t 1 t/hang.test.sh ) > "$TMP/out3" 2>&1 || rc=$?
  [ "$rc" = 1 ] || { cat "$TMP/out3" >&2; fail "a timed-out script must fail the run, got $rc"; }
  grep -q '^===== t/hang.test.sh (exit 124, .*timed out after 1s' "$TMP/out3" || { cat "$TMP/out3" >&2; fail "timeout not reported"; }
  pass "the per-script timeout ends a hung script and fails the run"
else
  echo "  note: timeout(1) not installed; per-script timeout case not run"
fi

# All pass -> 0. Missing script -> 2 before anything runs.
( cd "$REPO" && bash core/scripts/ci/run-tests-parallel.sh t/home.test.sh ) > "$TMP/out4" 2>&1 \
  || { cat "$TMP/out4" >&2; fail "an all-pass run must exit 0"; }
rc=0
( cd "$REPO" && bash core/scripts/ci/run-tests-parallel.sh t/home.test.sh t/nope.test.sh ) > "$TMP/out5" 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "a missing script must exit 2, got $rc"
grep -q 'no such test: t/nope.test.sh' "$TMP/out5" || fail "missing script not named"
! grep -q HOME_OK "$TMP/out5" || fail "scripts ran despite a missing script"
pass "all-pass exits 0; a missing script is refused before anything runs"

echo "ALL PASS: run-tests-parallel"
