#!/usr/bin/env bash
# hq-core: public
#
# local-guard-checks.sh - run the secret-guard hook tests on this machine, and
# only the ones whose guarded files changed. The checks and their paths live in
# core/scripts/ci/local-guard-checks.tsv. They moved off GitHub pr-checks on
# 2026-12-04; the gitleaks secret scan stays on GitHub as the backstop.
#
# This is an interim runner. The `hq check` engine (value-based product dev
# design, step 1) takes over the manifest when it lands; keep this file small.
#
# Usage:
#   local-guard-checks.sh [--base REF] [--head REF] [--check ID]...
#       Run the checks whose globs match a file changed between the merge base
#       of REF and HEAD. REF defaults to the branch's upstream, else
#       origin/main. Without --head, uncommitted and untracked files count as
#       changed too. --check ID runs that check whether or not it matched.
#   local-guard-checks.sh --all       run every check
#   local-guard-checks.sh --list      print the manifest
#   local-guard-checks.sh --parity    shard parity guard (below)
#   local-guard-checks.sh --pre-push <remote> <url>
#       Pre-push mode: read git's "<local-ref> <local-sha> <remote-ref>
#       <remote-sha>" lines on stdin and check the files the push adds. Called
#       from this repo's pre-push hook (.leak-scan/git-hooks/pre-push, turned
#       on per clone by .leak-scan/install-git-hooks.sh) only when
#       HQ_LOCAL_GUARD_CHECKS=1 or `git config hq.localGuardChecks true` (off
#       by default while the unit test pause,
#       indigo-pause-unit-test-ci-jobs-2026-12-03, holds).
#
# Each check runs from the repo root with a 60 s budget. Time is measured with
# a monotonic clock, and a check still running at its budget is stopped and
# fails; nothing sleeps. One line per check: skipped, passed or failed, with
# its time. Exit 0 = every check that ran passed, 1 = a check failed,
# 2 = usage or setup error. The checks run against the working tree.
#
# Shards: a slow test is split into several rows that run the same test file
# with a shard setting (`VAR=i/n bash core/scripts/tests/x.test.sh`). Each
# such test prints the case ids a shard owns with --list-cases. --parity runs
# every shard row of each test with --list-cases, and the test once unsharded,
# and fails when an id is in no shard, in two shards, or unknown.
#
# Bash 3.2-safe. Needs git and perl (both ship with git on every platform).

set -u

PROG="local-guard-checks"
BUDGET_S="${HQ_LOCAL_GUARD_BUDGET_S:-60}"   # override for tests of the budget path only

die() { echo "$PROG: $*" >&2; exit 2; }

ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel 2>/dev/null)" \
  || die "not inside a git checkout"
MANIFEST="${HQ_LOCAL_GUARD_MANIFEST:-$ROOT/core/scripts/ci/local-guard-checks.tsv}"
[ -f "$MANIFEST" ] || die "manifest not found: $MANIFEST"
cd "$ROOT" || die "cannot cd to $ROOT"

# timed() runs its perl under LC_ALL=C (Apple Perl 5.34 panics on an inherited
# C.utf8) and forks the check, so it goes through hq_perl_spawn, which puts the
# caller's locale back before the child execs.
# shellcheck source=../lib/perl-child-locale.sh
. "$ROOT/core/scripts/lib/perl-child-locale.sh" 2>/dev/null \
  || hq_perl_spawn() {
    local p="$1"; shift
    # shellcheck disable=SC2016,SC2097,SC2098
    HQ_PERL_LC_ALL="${LC_ALL-}" HQ_PERL_LC_ALL_SET="${LC_ALL+1}" LC_ALL=C \
      "${HQ_PERL_BIN:-perl}" -e 'if ($ENV{HQ_PERL_LC_ALL_SET}) { $ENV{LC_ALL} = $ENV{HQ_PERL_LC_ALL}; } else { delete $ENV{LC_ALL}; } delete @ENV{qw(HQ_PERL_LC_ALL HQ_PERL_LC_ALL_SET)}; '"$p" "$@"
  }

mode=changed base="" head="" want=""
while [ $# -gt 0 ]; do
  case "$1" in
    --all) mode=all; shift ;;
    --list) mode=list; shift ;;
    --parity) mode=parity; shift ;;
    --pre-push) mode=prepush; shift; break ;;   # remote and url follow; unused
    --base) [ $# -ge 2 ] || die "--base needs a ref"; base="$2"; shift 2 ;;
    --head) [ $# -ge 2 ] || die "--head needs a ref"; head="$2"; shift 2 ;;
    --check) [ $# -ge 2 ] || die "--check needs an id"; want="$want $2 "; shift 2 ;;
    -h|--help) sed -n '4,42p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
done

# Manifest rows as "id<TAB>feature<TAB>globs<TAB>command", comments dropped.
rows() { grep -v -e '^#' -e '^[[:space:]]*$' "$MANIFEST"; }

TAB="$(printf '\t')"
bad_rows="$(rows | awk -F'\t' 'NF != 4 || $3 == "" { print NR": "$1 }')"
[ -z "$bad_rows" ] || die "manifest rows need 4 tab-separated columns and globs: $bad_rows"
dup_ids="$(rows | cut -f1 | sort | uniq -d)"
[ -z "$dup_ids" ] || die "duplicate check ids: $dup_ids"

if [ "$mode" = list ]; then
  printf '%-44s %-20s %s\n' CHECK FEATURE PATHS
  rows | while IFS="$TAB" read -r id feature globs cmd; do
    printf '%-44s %-20s %s\n' "$id" "$feature" "$globs"
    printf '%-44s %-20s $ %s\n' "" "" "$cmd"
  done
  exit 0
fi

# --- shard parity ----------------------------------------------------------
# The test file of a row: the "bash <path>.test.sh" its command ends with.
row_test() { printf '%s\n' "$1" | sed -n 's/^\(\([A-Z_][A-Z0-9_]*=[^ ]* \)*\)bash \(core\/[^ ]*\.test\.sh\)$/\3/p'; }
row_env() { printf '%s\n' "$1" | sed -n 's/^\(\([A-Z_][A-Z0-9_]*=[^ ]* \)*\)bash core\/[^ ]*\.test\.sh$/\1/p'; }

if [ "$mode" = parity ]; then
  PT="$(mktemp -d "${TMPDIR:-/tmp}/hq-lgc-parity.XXXXXX")" || die "mktemp failed"
  trap 'rm -rf "$PT"' EXIT
  # Tests with more than one row whose command carries a shard setting.
  rows | while IFS="$TAB" read -r id _f _g cmd; do
    t="$(row_test "$cmd")"; e="$(row_env "$cmd")"
    [ -n "$t" ] && [ -n "$e" ] && printf '%s\t%s\t%s\n' "$t" "$id" "$e"
  done >"$PT/shards"
  bad=0
  cut -f1 "$PT/shards" | sort -u >"$PT/tests"
  while IFS= read -r t; do
    slug="$(basename "$t" .test.sh)"
    # Unsharded list, then every shard's list, all at once.
    env -u CRED_GUARD_SHARD -u HQ_TEST_SHARD -u CRED_GUARD_FASTPATH_PART \
      bash "$t" --list-cases </dev/null >"$PT/$slug.full" 2>"$PT/$slug.full.err" &
    n=0
    while IFS="$TAB" read -r tt id e; do
      [ "$tt" = "$t" ] || continue
      n=$((n + 1))
      # shellcheck disable=SC2086  # $e is the row's VAR=value words
      env $e bash "$t" --list-cases </dev/null >"$PT/$slug.shard.$id" 2>"$PT/$slug.shard.$id.err" &
    done <"$PT/shards"
    wait
    # The id is the word after "case"; any label after it is for people only
    # (it can hold a temp path that differs per run).
    awk '$1 == "case" { print $1, $2 }' "$PT/$slug.full" | sort >"$PT/$slug.want"
    cat "$PT/$slug".shard.* 2>/dev/null | awk '$1 == "case" { print $1, $2 }' | sort >"$PT/$slug.got"
    total="$(grep -c . "$PT/$slug.want")"
    missing="$(comm -23 "$PT/$slug.want" "$PT/$slug.got" | sort -u)"
    twice="$(uniq -d "$PT/$slug.got")"
    sort -u "$PT/$slug.got" >"$PT/$slug.gotu"
    extra="$(comm -13 "$PT/$slug.want" "$PT/$slug.gotu")"
    if [ "$total" -eq 0 ]; then
      bad=1; echo "parity $slug: FAILED, --list-cases printed no cases ($(head -c 200 "$PT/$slug.full.err"))"
    elif [ -z "$missing$twice$extra" ]; then
      echo "parity $slug: ok, $total cases across $n shards, each in exactly one"
    else
      bad=1
      echo "parity $slug: FAILED ($total cases, $n shards)"
      [ -z "$missing" ] || echo "  in no shard: $(printf '%s\n' "$missing" | head -5 | tr '\n' ' ')"
      [ -z "$twice" ] || echo "  in two or more shards: $(printf '%s\n' "$twice" | head -5 | tr '\n' ' ')"
      [ -z "$extra" ] || echo "  not in the unsharded list: $(printf '%s\n' "$extra" | head -5 | tr '\n' ' ')"
    fi
  done <"$PT/tests"
  [ -s "$PT/shards" ] || { echo "parity: no shard rows in the manifest"; exit 1; }
  exit "$bad"
fi

command -v perl >/dev/null 2>&1 || die "perl is required for the check timer"

# --- changed files ---------------------------------------------------------
ZERO=0000000000000000000000000000000000000000
CHANGED="$(mktemp "${TMPDIR:-/tmp}/hq-lgc-changed.XXXXXX")" || die "mktemp failed"
LOGDIR="$(mktemp -d "${TMPDIR:-/tmp}/hq-lgc-logs.XXXXXX")" || die "mktemp failed"
trap 'rm -f "$CHANGED"' EXIT

default_base() {
  local up
  up="$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null)" && [ -n "$up" ] \
    && { printf '%s' "$up"; return; }
  printf 'origin/main'
}

diff_range() { # base head -> names changed from merge-base(base, head) to head
  local mb
  git rev-parse --verify --quiet "$1^{commit}" >/dev/null || die "unknown base ref: $1"
  mb="$(git merge-base "$1" "$2" 2>/dev/null)" || mb="$1"
  git -c core.quotePath=false diff --name-only --no-renames "$mb" "$2" >>"$CHANGED" \
    || die "git diff failed for $mb..$2"
}

if [ "$mode" = changed ]; then
  [ -n "$base" ] || base="$(default_base)"
  if [ -n "$head" ]; then
    diff_range "$base" "$head"
  else
    diff_range "$base" HEAD
    git -c core.quotePath=false diff --name-only --no-renames HEAD >>"$CHANGED" 2>/dev/null
    git -c core.quotePath=false ls-files --others --exclude-standard >>"$CHANGED" 2>/dev/null
  fi
  echo "$PROG: files changed since $base: $(sort -u "$CHANGED" | grep -c .)"
elif [ "$mode" = prepush ]; then
  fallback="$(default_base)"
  while read -r _lref lsha _rref rsha; do
    [ -n "${lsha:-}" ] && [ "$lsha" != "$ZERO" ] || continue   # deletion: nothing to check
    if [ -n "${rsha:-}" ] && [ "$rsha" != "$ZERO" ] && git cat-file -e "$rsha^{commit}" 2>/dev/null; then
      diff_range "$rsha" "$lsha"
    else
      diff_range "$fallback" "$lsha"
    fi
  done
  echo "$PROG: files in this push: $(sort -u "$CHANGED" | grep -c .)"
fi

matches() { # globs -> 0 when any changed file matches any glob
  local globs="$1" g f
  local IFS=,
  for g in $globs; do
    while IFS= read -r f; do
      # shellcheck disable=SC2254  # the glob is the manifest pattern
      case "$f" in $g) return 0 ;; esac
    done <"$CHANGED"
  done
  return 1
}

# Run "$@" in its own process group with a hard budget. Prints the elapsed
# milliseconds on stdout; exit status is the command's, or 124 at the budget.
timed() { # budget_s log cmd...
  # shellcheck disable=SC2016 # perl program, single quotes on purpose
  hq_perl_spawn 'use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
    my ($budget, $log, @cmd) = @ARGV;
    my $t0 = clock_gettime(CLOCK_MONOTONIC);
    my $pid = fork;
    die "fork: $!\n" unless defined $pid;
    if (!$pid) {
      setpgrp(0, 0);
      open(STDIN, "<", "/dev/null");
      open(STDOUT, ">", $log) or exit 127;
      open(STDERR, ">&", \*STDOUT);
      exec(@cmd) or exit 127;
    }
    my $over = 0;
    local $SIG{ALRM} = sub { $over = 1; kill "TERM", -$pid; };
    alarm $budget;
    waitpid($pid, 0);
    my $st = $?;
    alarm 0;
    kill "KILL", -$pid if $over;
    printf "%d\n", (clock_gettime(CLOCK_MONOTONIC) - $t0) * 1000;
    exit 124 if $over;
    exit(($st & 127) ? 128 + ($st & 127) : $st >> 8);
  ' "$@"
}

ran=0 passed=0 failed=0 skipped=0
RESULTS="$(mktemp "${TMPDIR:-/tmp}/hq-lgc-rows.XXXXXX")" || die "mktemp failed"
trap 'rm -f "$CHANGED" "$RESULTS"' EXIT
rows >"$RESULTS"

while IFS="$TAB" read -r id feature globs cmd; do
  run=0
  case "$mode" in
    all) run=1 ;;
    *) case "$want" in *" $id "*) run=1 ;; esac
       [ "$run" = 1 ] || { matches "$globs" && run=1; } ;;
  esac
  if [ "$run" = 0 ]; then
    skipped=$((skipped + 1))
    printf '%-44s %-8s %8s  %s\n' "$id" skipped "-" "$feature"
    continue
  fi
  ran=$((ran + 1))
  log="$LOGDIR/$id.log"
  ms="$(timed "$BUDGET_S" "$log" bash -c "$cmd" </dev/null)"; rc=$?
  secs="$(awk -v ms="${ms:-0}" 'BEGIN { printf "%.1fs", ms / 1000 }')"
  if [ "$rc" -eq 0 ]; then
    passed=$((passed + 1))
    printf '%-44s %-8s %8s  %s\n' "$id" passed "$secs" "$feature"
  else
    failed=$((failed + 1))
    why="exit $rc"; [ "$rc" -eq 124 ] && why="over the ${BUDGET_S}s budget"
    printf '%-44s %-8s %8s  %s (%s; log %s)\n' "$id" failed "$secs" "$feature" "$why" "$log"
    tail -n 20 "$log" 2>/dev/null | sed 's/^/    | /'
  fi
done <"$RESULTS"

echo "$PROG: $ran ran, $passed passed, $failed failed, $skipped skipped"
[ "$failed" -eq 0 ] && rm -rf "$LOGDIR"
[ "$failed" -eq 0 ]
