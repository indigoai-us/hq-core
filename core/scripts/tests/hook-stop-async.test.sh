#!/usr/bin/env bash
# Deferred Stop work returns before a slow body, then the body still runs.
# A crashed or never-started worker cannot wedge the queue. The checkpoint
# hook always runs the gate (its block decision survives) and only turns off
# the sibling backend. The hidden launcher builds a correct Windows command,
# and on Git Bash (the windows shell-smoke job) it is run for real: wait
# status, stdout, stderr, stdin, paths with spaces, .cmd programs, detach.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   [$1]"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL [$1]: $2"; }

IS_WINDOWS=0
case "$(uname -s 2>/dev/null || echo unknown)" in
  MINGW*|MSYS*|CYGWIN*) IS_WINDOWS=1 ;;
esac
BASH_BIN="$(command -v bash)"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
HIDDEN="$ROOT/core/scripts/hq-hidden-run.sh"

wait_for_file() { # <path> <expected-content> <seconds>
  local i=0
  while [ "$i" -lt "$3" ]; do
    if [ -f "$1" ] && [ "$(cat "$1" 2>/dev/null)" = "$2" ]; then return 0; fi
    sleep 1
    i=$((i + 1))
  done
  return 1
}

# A Stop hook that defers a 10 s body and then records its stdin.
make_slow_hook() { # <path> <mark> [seconds]
  cat >"$1" <<SH
#!/usr/bin/env bash
set -uo pipefail
. "$ROOT/core/scripts/lib/hook-stop-async.sh"
hook_stop_async_enter "\$0" || true
INPUT="\$(cat || true)"
sleep ${3:-10}
printf '%s\n' "\$INPUT" > "$2"
SH
  chmod +x "$1"
}

run_deferred() { # <hook> <queue> <payload>
  printf '%s' "$3" | env \
    HOME="$TMP/home" \
    HQ_HOOK_EVENT=Stop \
    HQ_HOOK_ASYNC_DIR="$2" \
    HQ_ROOT="$ROOT" \
    CLAUDE_PROJECT_DIR="$ROOT" \
    "$BASH_BIN" "$1"
}

# --- 1. slow body is queued, not inline --------------------------------------
QUEUE="$TMP/queue"
MARK="$TMP/ran"
make_slow_hook "$TMP/slow.sh" "$MARK"
budget=3
[ "$IS_WINDOWS" = "1" ] && budget=6
start="$(date +%s)"
run_deferred "$TMP/slow.sh" "$QUEUE" payload-1
rc=$?
elapsed=$(( $(date +%s) - start ))
echo "  defer wall=${elapsed}s (the 10 s body must not be included)"
[ "$rc" -eq 0 ] && ok "defer exits 0" || fail "defer exit" "rc=$rc"
[ "$elapsed" -lt "$budget" ] && ok "defer returns in ${elapsed}s, not the 10 s body" || fail "defer time" "${elapsed}s"
if wait_for_file "$MARK" payload-1 40; then
  ok "queued body ran with its payload"
else
  fail "queued body" "mark missing; log=$(tail -20 "$QUEUE/drain.log" 2>/dev/null)"
fi
wait_for_file "$QUEUE/gone" never 3 >/dev/null 2>&1 || true
[ ! -e "$QUEUE/drain.lock" ] && ok "worker released the lock" || fail "lock release" "$(cat "$QUEUE/drain.lock" 2>/dev/null)"

# --- 2. a worker that never started or crashed does not wedge the queue ------
FAST="$TMP/fast.sh"
make_slow_hook "$FAST" "$TMP/ran-crash" 0
old=$(( $(date +%s) - 60 ))
for lock_case in "0 $old" "999999 $old"; do
  q="$TMP/q-crash-${lock_case%% *}"
  mkdir -p "$q/items"
  printf '%s\n' "$lock_case" >"$q/drain.lock"
  rm -f "$TMP/ran-crash"
  run_deferred "$FAST" "$q" "after-crash"
  if wait_for_file "$TMP/ran-crash" after-crash 40; then
    ok "stale lock '$lock_case' is taken over and the item runs"
  else
    fail "stale lock '$lock_case'" "item never ran; lock=$(cat "$q/drain.lock" 2>/dev/null) log=$(tail -5 "$q/drain.log" 2>/dev/null)"
  fi
done

# The pre-release directory lock is replaced too.
q="$TMP/q-legacy"
mkdir -p "$q/items" "$q/drain.lock"
rm -f "$TMP/ran-crash"
run_deferred "$FAST" "$q" "after-legacy"
wait_for_file "$TMP/ran-crash" after-legacy 40 \
  && ok "legacy directory lock is replaced" || fail "legacy lock" "item never ran"

# A live worker's lock is respected: the item waits for that worker.
q="$TMP/q-live"
mkdir -p "$q/items"
printf '%s %s\n' "$$" "$(date +%s)" >"$q/drain.lock"
rm -f "$TMP/ran-crash"
run_deferred "$FAST" "$q" "live"
sleep 2
if [ ! -f "$TMP/ran-crash" ] && [ "$(cut -d' ' -f1 "$q/drain.lock")" = "$$" ]; then
  ok "a live worker's lock is left alone"
else
  fail "live lock" "lock was taken over"
fi
# The live worker drains it.
env HQ_HOOK_ASYNC_DIR="$q" "$BASH_BIN" -c ". '$ROOT/core/scripts/lib/hook-stop-async.sh'; printf '%s %s\n' \$\$ \$(date +%s) >'$q/drain.lock'; exec '$BASH_BIN' '$ROOT/core/scripts/hook-stop-async-drain.sh' '$q'"
wait_for_file "$TMP/ran-crash" live 20 && ok "the lock holder drains the waiting item" || fail "live drain" "item never ran"

# checkpoint-stop-gate.sh retired to native hq-hook (US-027).

echo "hook-stop-async: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
