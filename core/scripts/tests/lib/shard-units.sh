# hq-core: public
# shard-units.sh - deterministic sharding for long hook tests, sourced by a
# test after it defines nothing yet that runs a hook.
#
# A test is a sequence of units: unit 0 is everything before the first
# shard_unit call, and each shard_unit call starts the next one. A unit is one
# assertion helper call or one inline block of hook runs and the assertions
# that read them. A run owns unit u when u % n == i.
#
#   HQ_TEST_SHARD="i/n"   run only the units this shard owns. Unset: all.
#   --list-cases          (or HQ_TEST_LIST_CASES=1) run no hook; print
#                         "case <u> <label>" for each unit this shard owns.
#                         core/scripts/ci/local-guard-checks.sh --parity
#                         compares the shards' lists with the unsharded list.
#
# In a unit this run does not own, su_hook does not run the hook (it reads and
# drops stdin and prints nothing) and ok/bad record nothing, so assertions in
# that unit count only in the shard that owns it. Helpers return early with
# `shard_unit "<label>"; unit_owned || return 0`.
#
# Sharding is by stable unit index only: no randomness, no timing.

SU_I=0
SU_N=1
SU_LIST=0
SU_U=0
SU_OWNED=1

su_init() { # "$@" of the test
  local a
  for a in "$@"; do [ "$a" = --list-cases ] && SU_LIST=1; done
  [ "${HQ_TEST_LIST_CASES:-}" = 1 ] && SU_LIST=1
  if [ -n "${HQ_TEST_SHARD:-}" ]; then
    case "$HQ_TEST_SHARD" in
      *[!0-9/]*|/*|*/|*/*/*|[!0-9]*) echo "FAIL: bad HQ_TEST_SHARD '$HQ_TEST_SHARD'" >&2; exit 1 ;;
    esac
    SU_I=$((10#${HQ_TEST_SHARD%/*}))
    SU_N=$((10#${HQ_TEST_SHARD#*/}))
    if [ "$SU_N" -lt 1 ] || [ "$SU_I" -ge "$SU_N" ]; then
      echo "FAIL: bad HQ_TEST_SHARD '$HQ_TEST_SHARD'" >&2; exit 1
    fi
  fi
  su_enter preamble
}

su_enter() { # label: decide ownership of unit SU_U
  if [ $((SU_U % SU_N)) -eq "$SU_I" ]; then
    if [ "$SU_LIST" = 1 ]; then
      SU_OWNED=0
      printf 'case %s %s\n' "$SU_U" "$1"
    else
      SU_OWNED=1
    fi
  else
    SU_OWNED=0
  fi
}

shard_unit() { # [label]
  SU_U=$((SU_U + 1))
  su_enter "${1:-unit}"
}

unit_owned() { [ "$SU_OWNED" = 1 ]; }

# su_hook CMD... : run CMD (a hook) only in an owned unit.
su_hook() {
  if unit_owned; then
    bash "$@"
  else
    [ -t 0 ] || cat >/dev/null
    return 0
  fi
}
