#!/usr/bin/env bash
# Run independent shell test scripts concurrently, at most N at a time, and
# print each script's complete log under its own label with its exit code.
# Exits 1 when any script fails or times out, 0 when every script passed.
#
# Usage: run-tests-parallel.sh [-j N] [-t SECONDS] [--] TEST...
#   TEST       a script path relative to the repo root. It runs under bash; a
#              "sh:" prefix runs it under sh instead (sh:core/scripts/x.test.sh).
#   -j N       concurrency (default: HQ_TEST_JOBS, else nproc clamped to 2..4).
#   -t SECONDS per-script timeout when timeout(1) exists (default 600).
#
# Isolation: every script gets its own empty HOME, so state a test (or the
# master-hook it drives) keeps under ~/.hq, such as the hq-anywhere flag cache,
# its negative-read stamp or the replay-recorder store, is never shared with a
# script running beside it. The caller's global git config stays visible
# through GIT_CONFIG_GLOBAL. Anything else found through HOME (for example
# Python packages installed with pip --user) is not, so pass only scripts that
# pass with an empty HOME. Scripts start in the order given; list the
# slowest first so the longest one does not start last.
set -uo pipefail

ROOT="$(git rev-parse --show-toplevel)"
JOBS="${HQ_TEST_JOBS:-}"
TIMEOUT_S=600

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    -j) [ $# -ge 2 ] || usage; JOBS="$2"; shift 2 ;;
    -t) [ $# -ge 2 ] || usage; TIMEOUT_S="$2"; shift 2 ;;
    --) shift; break ;;
    -*) usage ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || usage
if [ -z "$JOBS" ]; then
  JOBS="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"
  case "$JOBS" in ''|*[!0-9]*) JOBS=2 ;; esac
  [ "$JOBS" -ge 2 ] || JOBS=2
  [ "$JOBS" -le 4 ] || JOBS=4
fi
case "$JOBS" in ''|*[!0-9]*|0) echo "run-tests-parallel: -j must be a positive integer" >&2; exit 2 ;; esac
case "$TIMEOUT_S" in ''|*[!0-9]*|0) echo "run-tests-parallel: -t must be a positive integer" >&2; exit 2 ;; esac

# Refuse a missing script up front instead of reporting it as a test failure
# after every other script has run.
for spec in "$@"; do
  path="${spec#sh:}"
  [ -f "$ROOT/$path" ] || { echo "run-tests-parallel: no such test: $path" >&2; exit 2; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/hq-tests-parallel.XXXXXX")"
REAL_GIT_CONFIG_GLOBAL="${GIT_CONFIG_GLOBAL:-}"
if [ -z "$REAL_GIT_CONFIG_GLOBAL" ] && [ -n "${HOME:-}" ] && [ -f "$HOME/.gitconfig" ]; then
  REAL_GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
fi
TIMEOUT_BIN=""
command -v timeout >/dev/null 2>&1 && TIMEOUT_BIN="timeout"

declare -a SPECS=("$@")
declare -a PIDS=()
declare -a STATUS=()
declare -a SECS=()
declare -a STARTED=()

# shellcheck disable=SC2329 # invoked by the EXIT trap
cleanup() {
  local pid
  for pid in "${PIDS[@]:-}"; do
    [ -n "$pid" ] || continue
    kill "$pid" 2>/dev/null || true
  done
  for pid in "${PIDS[@]:-}"; do
    [ -n "$pid" ] || continue
    wait "$pid" 2>/dev/null || true
  done
  rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

start_one() { # <index>
  local i="$1" spec="${SPECS[$1]}" path runner=bash home="$TMP/home-$1"
  path="${spec#sh:}"
  [ "$path" = "$spec" ] || runner="sh"
  mkdir -p "$home"
  STARTED[i]="$SECONDS"
  (
    cd "$ROOT" || exit 1
    export HOME="$home"
    if [ -n "$REAL_GIT_CONFIG_GLOBAL" ]; then export GIT_CONFIG_GLOBAL="$REAL_GIT_CONFIG_GLOBAL"; fi
    if [ -n "$TIMEOUT_BIN" ]; then
      exec "$TIMEOUT_BIN" "${TIMEOUT_S}s" "$runner" "$path"
    fi
    exec "$runner" "$path"
  ) > "$TMP/$i.log" 2>&1 < /dev/null &
  PIDS[i]=$!
}

# Reap one finished child among the running ones; poll at 0.1 s so the next
# script starts as soon as a slot frees (bash 3.2 has no wait -n).
reap_one() {
  local i pid rc
  while :; do
    for i in "${!PIDS[@]}"; do
      pid="${PIDS[$i]}"
      [ -n "$pid" ] || continue
      if ! kill -0 "$pid" 2>/dev/null; then
        rc=0
        wait "$pid" || rc=$?
        STATUS[i]="$rc"
        SECS[i]=$((SECONDS - STARTED[i]))
        PIDS[i]=""
        return 0
      fi
    done
    sleep 0.1
  done
}

running=0
next=0
total="${#SPECS[@]}"
while [ "$next" -lt "$total" ] || [ "$running" -gt 0 ]; do
  if [ "$next" -lt "$total" ] && [ "$running" -lt "$JOBS" ]; then
    start_one "$next"
    next=$((next + 1))
    running=$((running + 1))
    continue
  fi
  reap_one
  running=$((running - 1))
done

RESULT=0
SUMMARY=""
for i in "${!SPECS[@]}"; do
  label="${SPECS[$i]#sh:}"
  rc="${STATUS[$i]}"
  note=""
  [ "$rc" != 124 ] || [ -z "$TIMEOUT_BIN" ] || note=" (timed out after ${TIMEOUT_S}s)"
  [ "$rc" = 0 ] || RESULT=1
  printf '\n===== %s (exit %s, %ss)%s =====\n' "$label" "$rc" "${SECS[$i]}" "$note"
  cat "$TMP/$i.log"
  SUMMARY="${SUMMARY}$(printf '%-4s %4ss  %s%s' "$([ "$rc" = 0 ] && echo ok || echo FAIL)" "${SECS[$i]}" "$label" "$note")"$'\n'
done
printf '\n===== summary (%s scripts, %s at a time, %ss wall) =====\n%s' "$total" "$JOBS" "$SECONDS" "$SUMMARY"
exit "$RESULT"
