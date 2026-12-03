#!/usr/bin/env bash
# hq-core: public
# Shared setup and helpers for the mandatory-scope-authorizer regression suite.
# Sourced by mandatory-scope-authorizer.test.sh and
# mandatory-scope-authorizer-feedback-shapes.test.sh, which CI runs in
# parallel. Not a test on its own.


ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Canonicalize. On macOS mktemp -d hands back /var/folders/... while /var is a
# symlink to /private/var, and the hook resolves its own root with `pwd -P`. The
# payload paths would then sit "outside" HQ_ROOT, every absolute-path case would
# normalize to empty, and the suite would report a pass-through as an allow —
# on this machine every case below [1] failed for that reason alone, against an
# untouched hook. CI runs on Linux, where /tmp is real, so it never showed there.
# Same treatment as core/scripts/tests/workflow-runner.test.sh.
TMP="$(cd "$TMP" && pwd -P)"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

REGRESSION_FAILURES=0

expect_exit() {
  local expected="$1" actual="$2" case_name="$3"
  if [ "$expected" = "$actual" ]; then
    echo "PASS: $case_name"
  else
    echo "FAIL: $case_name (expected exit $expected, got $actual)" >&2
    REGRESSION_FAILURES=$((REGRESSION_FAILURES + 1))
  fi
}

install_fixture() {
  local bound="${1:-}"
  rm -rf "${TMP:?}"/*
  mkdir -p "$TMP/.claude/hooks" "$TMP/core/scripts/lib" "$TMP/core/scripts" \
    "$TMP/companies/indigo/settings" "$TMP/companies/otherco/settings" \
    "$TMP/companies/cmp_FIXTURE/settings" "$TMP/companies/cmp_OTHER/settings" \
    "$TMP/companies/_template" "$TMP/core/docs" "$TMP/personal" \
    "$TMP/workspace/sessions/sess-bound" "$TMP/home/.hq"
  cp "$ROOT/.claude/hooks/mandatory-scope-authorizer.sh" "$TMP/.claude/hooks/"
  cp "$ROOT/.claude/hooks/bash-arith-subst-guard-lib.sh" "$ROOT/.claude/hooks/path-fold-lib.sh" "$TMP/.claude/hooks/"
  cp "$ROOT/core/scripts/lib/session-authz.sh" "$TMP/core/scripts/lib/"
  cp "$ROOT/core/scripts/lib/session-scope-capability.sh" "$TMP/core/scripts/lib/"
  cp "$ROOT/core/scripts/lib/hook-caller-lineage.sh" "$TMP/core/scripts/lib/"
  cp "$ROOT/core/scripts/lib/session-id.sh" "$TMP/core/scripts/lib/"
  cp "$ROOT/core/scripts/hqd-hook-flag-cache-lib.sh" "$TMP/core/scripts/"
  mkdir -p "$TMP/.codex/hooks"
  mkdir -p "$TMP/core/scripts" && cp "$ROOT/core/scripts/setup-path-flag.cjs" "$TMP/core/scripts/"
  cp "$ROOT/core/scripts/hook-lib.sh" "$TMP/core/scripts/"
  chmod +x "$TMP/.claude/hooks/mandatory-scope-authorizer.sh"

  printf 'companies:\n  indigo:\n    name: Indigo\n  otherco:\n    name: otherco\n' \
    > "$TMP/companies/manifest.yaml"
  touch "$TMP/companies/indigo/settings/.keep" "$TMP/companies/otherco/settings/.keep"
  touch "$TMP/core/docs/readme.md" "$TMP/personal/note.md" "$TMP/companies/_template/readme.md"
  printf 'sess-bound\n' > "$TMP/workspace/sessions/.current"
  export HOME="$TMP/home"

  if [ -n "$bound" ]; then
    printf 'company_slug: %s\n' "$bound" > "$TMP/workspace/sessions/sess-bound/meta.yaml"
    # shellcheck source=../lib/session-scope-capability.sh
    . "$ROOT/core/scripts/lib/session-scope-capability.sh"
    session_scope_mint "$TMP" "sess-bound" "$bound"
  fi
}

run_hook() {
  local payload="$1"
  local rc=0
  : > "$TMP/err.txt"
  printf '%s' "$payload" | "${BASH_BIN:-bash}" "$TMP/.claude/hooks/mandatory-scope-authorizer.sh" 2>"$TMP/err.txt" || rc=$?
  printf '%s' "$rc"
}

# Path blocks keep their Reason line. Arithmetic blocks carry their own
# explanation and rewrite hint, without claiming a company/path violation.
has_expected_block_reason() {
  if grep -q '^BLOCKED: Bash arithmetic check\.' "$TMP/err.txt"; then
    grep -Eq '^BLOCKED: Bash arithmetic check\. .+\.$' "$TMP/err.txt" \
      && { if grep -q '^BLOCKED: Bash arithmetic check\. .*command name' "$TMP/err.txt"; then
             grep -q '^Rewrite: write the command name literally, ' "$TMP/err.txt"
           else
             grep -q '^Rewrite: assign a literal number or an arithmetic result ' "$TMP/err.txt"
           fi; } \
      && ! grep -Eq 'Cross-company|Path:' "$TMP/err.txt"
  else
    grep -Eq '^Reason: .+' "$TMP/err.txt"
  fi
}

# Arguments: <feedback id> <expected exit> <command> [payload cwd]
scope_112_case() {
  local id="$1" expect="$2" command="$3" cwd="${4:-$TMP}"
  payload="$(jq -cn --arg cwd "$cwd" --arg command "$command" \
    '{tool_name:"Bash",session_id:"sess-bound",cwd:$cwd,tool_input:{command:$command}}')"
  scope_case_hook "$expect" "feedback_$id: $(printf '%s' "$command" | tr '\n' ' ')" - - "$payload"
}

# Parallel case runner.
#
# Each case runs the hook once in a fresh process and only reads the fixture,
# so a run of consecutive cases can run side by side. scope_case starts the
# hook in the background and queues the case; scope_case_flush waits for the
# queue and reports every queued case in the order it was written, with the
# same PASS and FAIL lines a serial run prints. A DEBUG trap flushes the queue
# before any top-level command that is not a registered case helper, so a
# fixture change, an err.txt check or a section header always sees every
# earlier case finished, and $TMP/err.txt holds the last case's stderr as it
# would after a serial run.
#
# A case runs at once, as before, unless all of these hold: SCOPE_CASE_JOBS
# is above 1, the shell is bash 4 or later and not a subshell, and the case
# helper was called directly from the test file's top level (not from another
# function, a sourced file or a pipeline). Helpers that let the hook write
# state a later case reads (child capabilities) are not registered.
# SCOPE_CASE_JOBS=1 runs every case serially.
SCOPE_CASE_JOBS="${SCOPE_CASE_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)}"
case "$SCOPE_CASE_JOBS" in '' | *[!0-9]* | 0) SCOPE_CASE_JOBS=1 ;; esac
SCOPE_CASE_HELPERS=" "
SCOPE_CASE_SEQ=0
SCOPE_Q_PID=()
SCOPE_Q_ID=()
SCOPE_Q_EXPECT=()
SCOPE_Q_LABEL=()
SCOPE_Q_POST=()
SCOPE_Q_ARG=()
SCOPE_Q_OUT=()

# scope_case_register <helper>...: cases these helpers start may be queued.
scope_case_register() {
  SCOPE_CASE_HELPERS+="$* "
  trap 'scope_case_debug_trap' DEBUG
}

# Under scope_case_source the trap also fires inside functions and
# subshells; it acts only on commands of the test file or the sourced case
# file themselves, in the main shell.
scope_case_debug_trap() {
  [ "${#SCOPE_Q_PID[@]}" -gt 0 ] || return 0
  [ "${BASHPID:-$$}" = "$$" ] || return 0
  case "${FUNCNAME[1]:-main}" in main | source) ;; *) return 0 ;; esac
  case "$SCOPE_CASE_HELPERS" in
    *" ${BASH_COMMAND%%[[:space:]]*} "*) return 0 ;;
  esac
  scope_case_flush
  return 0
}

SCOPE_CASE_IN_SOURCE=0
scope_case_can_queue() {
  local n="${#FUNCNAME[@]}" i outer
  [ "$SCOPE_CASE_JOBS" -gt 1 ] || return 1
  [ "${BASH_VERSINFO[0]}" -ge 4 ] || return 1
  [ "${BASHPID:-}" = "$$" ] || return 1
  [ "$n" -ge 3 ] && [ "${FUNCNAME[$((n - 1))]}" = main ] || return 1
  i=$((n - 2))
  # A case file sourced by scope_case_source: main, scope_case_source, source.
  if [ "${FUNCNAME[$i]}" = scope_case_source ]; then
    [ "$SCOPE_CASE_IN_SOURCE" = 1 ] && [ "$i" -ge 2 ] && [ "${FUNCNAME[$((i - 1))]}" = source ] || return 1
    i=$((i - 2))
  fi
  outer="${FUNCNAME[$i]}"
  while [ "$i" -gt 0 ]; do
    i=$((i - 1))
    [ "${FUNCNAME[$i]}" != source ] || return 1
  done
  case "$SCOPE_CASE_HELPERS" in *" $outer "*) return 0 ;; esac
  return 1
}

# scope_case_source <file>: source a file of case-helper calls with the
# trap active in it, so its consecutive cases run side by side too.
scope_case_source() {
  scope_case_flush
  SCOPE_CASE_IN_SOURCE=1
  set -T
  # shellcheck disable=SC1090
  . "$1"
  set +T
  SCOPE_CASE_IN_SOURCE=0
  scope_case_flush
}

# The hook run itself. Mode cap: stdout is captured ahead of the exit code,
# as rc="$(run_hook ...)" does. Mode pass: stdout passes through. Mode null:
# stdout is discarded. Prints "<rc>\n<seconds>" to <id>.rc.
scope_case_exec() {
  local id="$1" mode="$2" payload="$3" rc=0 started=$SECONDS
  shift 3
  : > "$TMP/.cases/$id.err"
  case "$mode" in
    cap | pass) printf '%s' "$payload" | "$@" >"$TMP/.cases/$id.out" 2>"$TMP/.cases/$id.err" || rc=$? ;;
    null) printf '%s' "$payload" | "$@" >/dev/null 2>"$TMP/.cases/$id.err" || rc=$? ;;
  esac
  printf '%s\n%s\n' "$rc" "$((SECONDS - started))" > "$TMP/.cases/$id.rc"
}

# scope_case <expect> <label> <post|-> <post-arg> <mode> <payload> <command>...
# Runs <command> with <payload> on stdin and checks its exit code with
# expect_exit. <post>, when given, then runs as <post> <rc> <post-arg> <secs>
# with $TMP/err.txt holding the case's stderr.
scope_case() {
  local expect="$1" label="$2" post="$3" arg="$4" mode="$5" payload="$6" id
  shift 6
  SCOPE_CASE_SEQ=$((SCOPE_CASE_SEQ + 1))
  id="$SCOPE_CASE_SEQ"
  mkdir -p "$TMP/.cases"
  if ! scope_case_can_queue; then
    scope_case_exec "$id" "$mode" "$payload" "$@"
    scope_case_report "$id" "$expect" "$label" "$post" "$arg" "$mode"
    return 0
  fi
  if [ "${#SCOPE_Q_PID[@]}" -ge "$SCOPE_CASE_JOBS" ]; then
    wait "${SCOPE_Q_PID[$(( ${#SCOPE_Q_PID[@]} - SCOPE_CASE_JOBS ))]}" 2>/dev/null || true
  fi
  scope_case_exec "$id" "$mode" "$payload" "$@" &
  SCOPE_Q_PID+=("$!")
  SCOPE_Q_ID+=("$id")
  SCOPE_Q_EXPECT+=("$expect")
  SCOPE_Q_LABEL+=("$label")
  SCOPE_Q_POST+=("$post")
  SCOPE_Q_ARG+=("$arg")
  SCOPE_Q_OUT+=("$mode")
}

scope_case_report() {
  local id="$1" expect="$2" label="$3" post="$4" arg="$5" mode="$6" rc secs
  { read -r rc; read -r secs; } < "$TMP/.cases/$id.rc"
  [ "$mode" != cap ] || rc="$(cat "$TMP/.cases/$id.out")$rc"
  [ "$mode" != pass ] || cat "$TMP/.cases/$id.out"
  cp "$TMP/.cases/$id.err" "$TMP/err.txt"
  rm -f "$TMP/.cases/$id.rc" "$TMP/.cases/$id.out" "$TMP/.cases/$id.err"
  expect_exit "$expect" "$rc" "$label"
  [ "$post" = - ] || "$post" "$rc" "$arg" "$secs"
}

scope_case_flush() {
  local i
  for i in "${!SCOPE_Q_PID[@]}"; do
    wait "${SCOPE_Q_PID[$i]}" 2>/dev/null || true
  done
  for i in "${!SCOPE_Q_PID[@]}"; do
    scope_case_report "${SCOPE_Q_ID[$i]}" "${SCOPE_Q_EXPECT[$i]}" "${SCOPE_Q_LABEL[$i]}" \
      "${SCOPE_Q_POST[$i]}" "${SCOPE_Q_ARG[$i]}" "${SCOPE_Q_OUT[$i]}"
  done
  SCOPE_Q_PID=() SCOPE_Q_ID=() SCOPE_Q_EXPECT=() SCOPE_Q_LABEL=() SCOPE_Q_POST=() SCOPE_Q_ARG=() SCOPE_Q_OUT=()
}

# scope_case_hook <expect> <label> <post|-> <post-arg> <payload> [NAME=value...]
# One hook run, as run_hook or run_hook_env does it.
scope_case_hook() {
  local expect="$1" label="$2" post="$3" arg="$4" payload="$5"
  shift 5
  if [ "$#" -gt 0 ]; then
    scope_case "$expect" "$label" "$post" "$arg" cap "$payload" \
      env "$@" "${BASH_BIN:-bash}" "$TMP/.claude/hooks/mandatory-scope-authorizer.sh"
  else
    scope_case "$expect" "$label" "$post" "$arg" cap "$payload" \
      "${BASH_BIN:-bash}" "$TMP/.claude/hooks/mandatory-scope-authorizer.sh"
  fi
}

# The suite redefines run_hook_env partway through part 1; this is the
# later definition, which is the one in effect for the feedback-shapes part.
run_hook_env() {
  # run_hook_env <payload> [NAME=value ...]: the hook with extra environment.
  local payload="$1" rc=0
  shift
  : > "$TMP/err.txt"
  printf '%s' "$payload" | env "$@" "${BASH_BIN:-bash}" "$TMP/.claude/hooks/mandatory-scope-authorizer.sh" 2>"$TMP/err.txt" || rc=$?
  printf '%s' "$rc"
}
