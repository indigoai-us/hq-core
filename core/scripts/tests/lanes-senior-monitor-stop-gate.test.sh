#!/usr/bin/env bash
# hq-core: public
# Wiring tests for the hq-cli-backed lane reminder and Stop gate.
#
# Lane store parsing and Monitor evidence live in hq-cli. This suite therefore
# stubs only the CLI boundary and tests the shell wiring, engine forwarding,
# Stop protocol, loud failure paths and remedy-safe recursion guard.

set -uo pipefail

SRC="${C179B_SOURCE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)}"
STOP_SRC="$SRC/.claude/hooks/lanes-senior-monitor-stop-gate.sh"
REMINDER_SRC="$SRC/core/scripts/lib/lanes-senior-monitor.sh"
RESOLVER_SRC="$SRC/core/scripts/lib/resolve-hq-bin.sh"
WRAP_SS="$SRC/core/hooks/SessionStart/45-lanes-senior-monitor.sh"
WRAP_UPS="$SRC/core/hooks/UserPromptSubmit/45-lanes-senior-monitor.sh"
MASTER_SRC="$SRC/core/scripts/tests/fixtures/us027-retired/.claude/hooks/master-hook.sh"
PROBE_SRC="$SRC/.claude/hooks/hook-timeout-probe.sh"
GATE_SRC="$SRC/.claude/hooks/hook-gate.sh"
REGISTRY_SRC="$SRC/.claude/hooks/hook-registry.json"
ADAPTER_CORE_SRC="$SRC/core/scripts/lib/hook-adapter-core.sh"
AUTO_BIND_SRC="$SRC/core/scripts/lib/session-auto-bind.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FAIL=0
pass() { echo "  ok: $*"; }
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
contains() {
  case "$1" in
    *"$2"*) return 0 ;;
    *) return 1 ;;
  esac
}
assert_contains() {
  contains "$1" "$2" || fail "$3: missing '$2' in: $1"
}
assert_not_contains() {
  contains "$1" "$2" && fail "$3: unexpectedly contains '$2' in: $1"
}
assert_empty() {
  [ -z "$1" ] || fail "$2: expected empty, got: $1"
}

[ -f "$STOP_SRC" ] || { echo "FAIL: missing Stop shim" >&2; exit 1; }
[ -f "$REMINDER_SRC" ] || { echo "FAIL: missing reminder shim" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq unavailable" >&2; exit 0; }

FIX="$TMP/fixture"
BIN="$TMP/bin"
NODE_BIN="$(command -v node 2>/dev/null || true)"
[ -n "$NODE_BIN" ] || { echo "FAIL: node is required for the bounded hq runner test" >&2; exit 1; }
NODE_ONLY_DIR="$TMP/node-only"
mkdir -p "$FIX/.claude/hooks" "$FIX/core/hooks" "$FIX/core/scripts/lib" "$BIN" "$NODE_ONLY_DIR"
ln -s "$NODE_BIN" "$NODE_ONLY_DIR/node"
cp "$AUTO_BIND_SRC" "$FIX/core/scripts/lib/session-auto-bind.sh"
# Keep this shell-wiring fixture on the CLI path. Lane-presence behavior is
# exercised separately by lanes-senior-monitor-fast-exit.test.sh.
mkdir -p "$FIX/workspace/lanes/lanes"
printf '%s\n' '{"lane_id":"fixture-lane","state":"running","senior":{"kind":"session","id":"senior-1"}}' \
  > "$FIX/workspace/lanes/lanes/fixture-lane.json"
cp "$MASTER_SRC" "$FIX/.claude/hooks/master-hook.sh"
cp "$PROBE_SRC" "$FIX/.claude/hooks/hook-timeout-probe.sh"
cp "$ADAPTER_CORE_SRC" "$FIX/core/scripts/lib/hook-adapter-core.sh"
cp "$(dirname "$ADAPTER_CORE_SRC")/perl-child-locale.sh" "$FIX/core/scripts/lib/perl-child-locale.sh"
cp "$GATE_SRC" "$FIX/.claude/hooks/hook-gate.sh"
cp "$STOP_SRC" "$FIX/.claude/hooks/lanes-senior-monitor-stop-gate.sh"
mkdir -p "$FIX/core/scripts/lib"

jq -n '{hooks:{Stop:[{matcher:"",hooks:[{id:"lanes-senior-monitor-stop-gate",script:".claude/hooks/lanes-senior-monitor-stop-gate.sh",timeout:30,gated:true}]}]}}' \
  > "$FIX/.claude/hooks/hook-registry.json"

STUB_MODE_FILE="$TMP/stub-mode"
STUB_LOG="$TMP/stub-args.log"
STUB_ENV_LOG="$TMP/stub-env.log"
export TEST_STUB_MODE_FILE="$STUB_MODE_FILE" TEST_STUB_LOG="$STUB_LOG" TEST_STUB_ENV_LOG="$STUB_ENV_LOG"
cat > "$BIN/hq" <<'SH'
#!/usr/bin/env bash
set -uo pipefail
cat >/dev/null 2>&1 || true
mode="$(cat "$TEST_STUB_MODE_FILE" 2>/dev/null || printf 'pass')"
printf '%s\n' "$*" >> "$TEST_STUB_LOG"
printf '%s\n' "${HQ_NO_UPDATE_CHECK:-}" >> "$TEST_STUB_ENV_LOG"
if [ "${1:-}" != "runners" ] || [ "${2:-}" != "monitor-check" ]; then
  echo "stub hq: unexpected command" >&2
  exit 64
fi
stub_engine=claude
previous_arg=""
for current_arg in "$@"; do
  if [ "$previous_arg" = "--engine" ]; then
    stub_engine="$current_arg"
  fi
  previous_arg="$current_arg"
done
emit_check_json() {
  jq --arg engine "$stub_engine" '.engine = $engine'
}
# Hanging modes sleep in a detached child with its own stdio and wait on it.
# A TERM from the gate's runner then ends this stub at once. A foreground sleep
# would outlive the stub and hold the gate's command-substitution pipe open
# for its full length, which made every timeout case wait far past its deadline.
stub_hang() {
  sleep "$1" </dev/null >/dev/null 2>&1 &
  wait "$!"
}
if [ "${3:-}" = "--reminder" ]; then
  case "$mode" in
    reminder-timeout)
    stub_hang 12
    printf '%s\n' 'late reminder output must not escape'
    exit 0
    ;;
    reminder|active-a|active-b)
    printf '%s\n' 'CLI-REMINDER timeout_ms=1800000 persistent=true'
    exit 0
    ;;
  esac
  echo "stub hq: reminder unavailable" >&2
  exit 3
fi
case "$mode" in
  pass)
    printf '%s\n' '{"ok":true,"action":"monitor-check","session_id":"senior-1","engine":"claude","active_lane_ids":[],"covered_lane_ids":[],"uncovered_lane_ids":[]}' | emit_check_json
    exit 0
    ;;
  blocked)
    printf '%s\n' '{"ok":false,"action":"monitor-check","session_id":"senior-1","engine":"claude","active_lane_ids":["lane-a"],"covered_lane_ids":[],"uncovered_lane_ids":["lane-a"],"monitor_calls":[{"command":"hq runners watch lane-a","timeout_ms":1800000,"persistent":true}]}' | emit_check_json
    exit 2
    ;;
  no-lanes|terminal)
    printf '%s\n' '{"ok":true,"action":"monitor-check","session_id":"senior-1","engine":"claude","active_lane_ids":[],"covered_lane_ids":[],"uncovered_lane_ids":[]}' | emit_check_json
    exit 0
    ;;
  active-a)
    printf '%s\n' '{"ok":false,"action":"monitor-check","session_id":"senior-1","engine":"claude","active_lane_ids":["lane-a"],"covered_lane_ids":[],"uncovered_lane_ids":["lane-a"],"monitor_calls":[{"command":"hq runners watch lane-a","timeout_ms":1800000,"persistent":true}]}' | emit_check_json
    exit 2
    ;;
  active-b)
    printf '%s\n' '{"ok":false,"action":"monitor-check","session_id":"senior-1","engine":"claude","active_lane_ids":["lane-b"],"covered_lane_ids":[],"uncovered_lane_ids":["lane-b"],"monitor_calls":[{"command":"hq runners watch lane-b","timeout_ms":1800000,"persistent":true}]}' | emit_check_json
    exit 2
    ;;
  reminder-timeout)
    printf '%s\n' '{"ok":false,"action":"monitor-check","session_id":"senior-1","engine":"claude","active_lane_ids":["lane-a"],"covered_lane_ids":[],"uncovered_lane_ids":["lane-a"],"monitor_calls":[]}' | emit_check_json
    exit 2
    ;;
  error)
    echo 'stub hq: simulated monitor-check failure' >&2
    exit 3
    ;;
  hang)
    stub_hang 3
    echo 'stub hq: hang completed unexpectedly' >&2
    exit 3
    ;;
  slow-first-then-pass)
    call_count="$(awk 'END { print NR + 0 }' "$TEST_STUB_LOG")"
    if [ "$call_count" -eq 1 ]; then
      stub_hang 3
      echo 'stub hq: first call timed out' >&2
      exit 3
    fi
    printf '%s\n' '{"ok":true,"action":"monitor-check","session_id":"senior-1","engine":"claude","active_lane_ids":[],"covered_lane_ids":[],"uncovered_lane_ids":[]}' | emit_check_json
    exit 0
    ;;
  double-hang)
    stub_hang 3
    echo 'stub hq: call timed out' >&2
    exit 3
    ;;
  exit-124)
    exit 124
    ;;
  exit-137)
    exit 137
    ;;
  exit-143)
    exit 143
    ;;
  *)
    echo "stub hq: unknown test mode $mode" >&2
    exit 64
    ;;
esac
SH
chmod +x "$BIN/hq"

write_mode() { printf '%s\n' "$1" > "$STUB_MODE_FILE"; }
reset_stub() {
  write_mode "$1"
  : > "$STUB_LOG"
  : > "$STUB_ENV_LOG"
}
stub_call_count() {
  wc -l < "$STUB_LOG" | tr -d '[:space:]'
}
stub_session_check_count() {
  awk '/--session/ && /--json/ { count++ } END { print count + 0 }' "$STUB_LOG"
}
monitor_cache_file() {
  find "$1/hq-cli/lanes-senior-monitor" -type f -name '*.monitor.json' -print 2>/dev/null | head -n 1
}
make_monitor_cache_stale() {
  local cache_file="$1" stale_file
  stale_file="$cache_file.stale"
  jq '.checked_at_epoch = (.checked_at_epoch - 1000)' "$cache_file" > "$stale_file" \
    && mv -f "$stale_file" "$cache_file"
}

PAYLOAD_PASS='{"session_id":"senior-1","hook_event_name":"Stop","stop_hook_active":false}'
PAYLOAD_ACTIVE='{"session_id":"senior-1","hook_event_name":"Stop","stop_hook_active":true}'
PATH_WITH_HQ="$BIN:$NODE_ONLY_DIR:/usr/local/bin:/usr/bin:/bin"
PATH_WITHOUT_HQ="$TMP/no-hq:$NODE_ONLY_DIR:/usr/bin:/bin"
# "Missing hq" means missing everywhere the gate looks: PATH and
# the install-location fallback (feedback_26faa03c). Keep the machine's own hq
# out of the fallback so the missing-hq cases stay deterministic.
#
# The resolver's install-directory list is fixed in code (no env override), so
# each fixture gets a copy of the resolver with that one line rewritten to
# test directories. The removed HQ_CLI_BIN / HQ_CLI_FALLBACK_DIRS overrides are
# exported here so every case below also proves they are ignored.
export HQ_CLI_BIN="$BIN/hq" HQ_CLI_FALLBACK_DIRS="$BIN"
install_resolver() {
  local root="$1" dirs="$2"
  mkdir -p "$root/core/scripts/lib"
  awk -v d="$dirs" '/# HQ_BIN_DEFAULT_DIRS$/ { print "  dirs=\"" d "\" # HQ_BIN_DEFAULT_DIRS"; next } { print }' \
    "$RESOLVER_SRC" > "$root/core/scripts/lib/resolve-hq-bin.sh"
  grep -qF "dirs=\"$dirs\" # HQ_BIN_DEFAULT_DIRS" "$root/core/scripts/lib/resolve-hq-bin.sh" \
    || { echo "install_resolver: could not rewrite the dir list" >&2; exit 1; }
}
# Build a gate fixture whose resolver searches DIRS.
make_gate_fixture() {
  local root="$1" dirs="$2"
  rm -rf "$root"; mkdir -p "$root"; cp -R "$FIX/." "$root/"
  install_resolver "$root" "$dirs"
}
# Build a reminder fixture (SessionStart wrapper + shim) whose resolver searches DIRS.
make_reminder_fixture() {
  local root="$1" dirs="$2"
  make_gate_fixture "$root" "$dirs"
  mkdir -p "$root/core/hooks/SessionStart"
  cp "$REMINDER_SRC" "$root/core/scripts/lib/lanes-senior-monitor.sh"
  cp "$WRAP_SS" "$root/core/hooks/SessionStart/45-lanes-senior-monitor.sh"
}
install_resolver "$FIX" "$TMP/no-hq"
chmod go-w "$BIN" "$BIN/hq"
PERL_ONLY_DIR="$TMP/perl-only-bin"
mkdir -p "$PERL_ONLY_DIR"
for program in awk bash cat date env grep head jq mktemp perl rm sleep tr; do
  real="$(command -v "$program" 2>/dev/null || true)"
  [ -n "$real" ] && ln -s "$real" "$PERL_ONLY_DIR/$program"
done
ln -s "$BIN/hq" "$PERL_ONLY_DIR/hq"
PATH_WITH_PERL="$PERL_ONLY_DIR"
WATCHDOG_ONLY_DIR="$TMP/watchdog-only-bin"
mkdir -p "$WATCHDOG_ONLY_DIR"
for program in awk bash cat date env grep head jq mktemp rm sleep tr; do
  real="$(command -v "$program" 2>/dev/null || true)"
  [ -n "$real" ] && ln -s "$real" "$WATCHDOG_ONLY_DIR/$program"
done
ln -s "$BIN/hq" "$WATCHDOG_ONLY_DIR/hq"
PATH_WITH_WATCHDOG="$WATCHDOG_ONLY_DIR"
if [ "$(env PATH="$PATH_WITH_HQ" bash -c 'command -v hq')" = "$BIN/hq" ]; then
  pass "hq-present PATH resolves to the test stub"
else
  fail "hq-present PATH does not resolve to the test stub"
fi
if env -u HOME PATH="$PATH_WITHOUT_HQ" bash -c 'command -v hq >/dev/null 2>&1'; then
  fail "missing-hq PATH exposes an installed hq CLI"
else
  pass "missing-hq PATH excludes the installed hq CLI"
fi

run_master() {
  local payload="$1" path_env="$2" home_override="${3-$TMP/test-home}" root="${4:-$FIX}"; local errf outf
  errf="$(mktemp "$TMP/master-err.XXXXXX")"
  outf="$(mktemp "$TMP/master-out.XXXXXX")"
  MRC=0
  printf '%s' "$payload" | env -u HQ_HARNESS -u HQ_WORK_MESH_HARNESS -u HQ_CHECKPOINT_RUNTIME \
    HQ_ROOT="$root" CLAUDE_PROJECT_DIR="$root" HQ_ALLOW_HQ_WORKTREE=1 \
    HOME="$home_override" HQ_HOOK_TIMEOUT_SENTRY=0 PATH="$path_env" bash "$root/.claude/hooks/master-hook.sh" Stop \
    > "$outf" 2> "$errf" || MRC=$?
  MOUT="$(cat "$outf")"
  MERR="$(cat "$errf")"
  rm -f "$outf" "$errf"
}

run_direct() {
  local script="$1" payload="$2" path_env="$3" engine="${4:-claude}"; local errf outf
  errf="$(mktemp "$TMP/direct-err.XXXXXX")"
  outf="$(mktemp "$TMP/direct-out.XXXXXX")"
  DRC=0
  printf '%s' "$payload" | env HQ_ROOT="$FIX" CLAUDE_PROJECT_DIR="$FIX" \
    HQ_HARNESS="$engine" HQ_HOOK_TIMEOUT_SENTRY=0 HOME="$TMP/test-home" \
    XDG_CACHE_HOME="$TMP/direct-cache" PATH="$path_env" \
    bash "$script" > "$outf" 2> "$errf" || DRC=$?
  DOUT="$(cat "$outf")"
  DERR="$(cat "$errf")"
  rm -f "$outf" "$errf"
}

echo "[1] Claude Stop wiring and exit mapping"
reset_stub pass
run_master "$PAYLOAD_PASS" "$PATH_WITH_HQ"
[ "$MRC" = "0" ] && pass "no active lanes passes with exit 0" || fail "no active lanes rc=$MRC stderr=$MERR"
assert_empty "$MOUT" "no active lanes stdout"
assert_empty "$MERR" "no active lanes stderr"
contains "$(cat "$STUB_LOG")" '--engine claude' && pass "Claude engine is explicit" || fail "Claude engine was not forwarded"
contains "$(cat "$STUB_ENV_LOG")" '1' && pass "self-update is disabled for the bounded hq call" || fail "HQ_NO_UPDATE_CHECK was not set"

reset_stub blocked
run_master "$PAYLOAD_PASS" "$PATH_WITH_HQ"
[ "$MRC" = "0" ] && pass "uncovered lane maps to a structured Claude Stop block" || fail "uncovered rc=$MRC stderr=$MERR"
assert_contains "$MOUT" '"decision":"block"' "uncovered block JSON"
assert_contains "$MOUT" 'lane-a' "uncovered lane id"
assert_contains "$MOUT" 'hq runners watch lane-a' "exact Monitor command"
assert_contains "$MOUT" 'hq runners stop <lane-id>' "stop remedy"
assert_contains "$MOUT" 'hq runners reparent <lane-id>' "reparent remedy"

reset_stub error
run_master "$PAYLOAD_PASS" "$PATH_WITH_HQ"
[ "$MRC" = "0" ] && pass "hq exit 3 fails closed as a structured Claude Stop block" || fail "hq error rc=$MRC"
assert_contains "$MERR" 'exited 3' "hq error stderr"
assert_contains "$MERR" 'simulated monitor-check failure' "hq error detail"
assert_contains "$MOUT" '"decision":"block"' "hq error block JSON"

reset_stub pass
run_master "$PAYLOAD_PASS" "$PATH_WITHOUT_HQ" ""
[ "$MRC" = "0" ] && pass "missing hq is loud and blocks Claude" || fail "missing hq rc=$MRC"
assert_contains "$MERR" 'hq CLI is missing' "missing hq stderr"
assert_contains "$MOUT" '"decision":"block"' "missing hq block JSON"

# feedback_26faa03c: hq absent from the hook's PATH but installed where the
# session finds it is not "missing".
gate_blocked() { case "$MERR$MOUT" in *'hq CLI is missing'*|*'"decision":"block"'*) return 0 ;; esac; return 1; }
make_gate_fixture "$TMP/gate-safe" "relbin:$TMP/no-hq:$BIN"
reset_stub pass
run_master "$PAYLOAD_PASS" "$PATH_WITHOUT_HQ" "" "$TMP/gate-safe"
gate_blocked && fail "hq in an install location was reported missing: $MERR $MOUT" \
  || pass "hq found in an install location outside PATH"

# Critical 1 (adversarial review): env cannot name the binary or the search list.
# HQ_CLI_BIN and HQ_CLI_FALLBACK_DIRS point at a working hq, yet the gate whose
# fixed list holds no hq still reports hq missing.
reset_stub pass
HQ_CLI_BIN="$BIN/hq" HQ_CLI_FALLBACK_DIRS="$BIN" run_master "$PAYLOAD_PASS" "$PATH_WITHOUT_HQ" ""
gate_blocked && pass "Stop gate ignores HQ_CLI_BIN and HQ_CLI_FALLBACK_DIRS" \
  || fail "Stop gate ran an hq named by env: $MERR $MOUT"
[ "$(stub_call_count)" = "0" ] && pass "env-named hq was never executed" || fail "env-named hq was executed"
for var in HQ_CLI_BIN HQ_CLI_FALLBACK_DIRS HQ_ROOT; do
  grep -v '^[[:space:]]*#' "$RESOLVER_SRC" | grep -q "$var" \
    && fail "resolver code reads $var" || pass "resolver code does not read $var"
done

# Critical 2 (adversarial review): unsafe directories and binaries are skipped.
GW_DIR="$TMP/ow-dir-bin"; OW_DIR="$TMP/ow-bin"; LINK_DIR="$TMP/link-bin"; GW_TARGET="$TMP/ow-target"
mkdir -p "$GW_DIR" "$OW_DIR" "$LINK_DIR" "$GW_TARGET"
cp "$BIN/hq" "$GW_DIR/hq"; cp "$BIN/hq" "$OW_DIR/hq"; cp "$BIN/hq" "$GW_TARGET/hq"
ln -sf "$GW_TARGET/hq" "$LINK_DIR/hq"
chmod 777 "$GW_DIR"; chmod 755 "$GW_DIR/hq"
chmod 755 "$OW_DIR"; chmod 757 "$OW_DIR/hq"
chmod 755 "$LINK_DIR" "$GW_TARGET"; chmod 757 "$GW_TARGET/hq"
for unsafe in "$GW_DIR" "$OW_DIR" "$LINK_DIR"; do
  make_gate_fixture "$TMP/gate-unsafe" "$unsafe"
  reset_stub pass
  run_master "$PAYLOAD_PASS" "$PATH_WITHOUT_HQ" "" "$TMP/gate-unsafe"
  gate_blocked && pass "Stop gate skips unsafe hq in $(basename "$unsafe")" \
    || fail "Stop gate ran unsafe hq in $(basename "$unsafe"): $MERR $MOUT"
done
# Homebrew's bin (/opt/homebrew/bin, Intel /usr/local/bin) is owner:admin 775.
# A group-writable directory owned by the current user is trusted, so the
# fallback still finds a Homebrew hq (adversarial review r2).
HB_DIR="$TMP/homebrew-bin"; mkdir -p "$HB_DIR"; cp "$BIN/hq" "$HB_DIR/hq"
chmod 775 "$HB_DIR"; chmod 775 "$HB_DIR/hq"
make_gate_fixture "$TMP/gate-homebrew" "$HB_DIR"
reset_stub pass
run_master "$PAYLOAD_PASS" "$PATH_WITHOUT_HQ" "" "$TMP/gate-homebrew"
gate_blocked && fail "Stop gate rejected a user-owned 775 Homebrew-style bin: $MERR $MOUT" \
  || pass "Stop gate uses hq from a user-owned group-writable (Homebrew) bin"
[ "$(stub_call_count)" -ge 1 ] && pass "Homebrew-style hq ran monitor-check" || fail "Homebrew-style hq was not called"
UNSAFE_LIB="$TMP/unsafe-lib"; install_resolver "$UNSAFE_LIB" "$GW_DIR:$OW_DIR:$LINK_DIR:$BIN"
RESOLVED="$(env -u HQ_CLI_BIN -u HQ_CLI_FALLBACK_DIRS PATH="/usr/bin:/bin" bash -c \
  '. "$1"; resolve_hq_bin; printf "%s|%s" "$HQ_BIN" "$PATH"' _ "$UNSAFE_LIB/core/scripts/lib/resolve-hq-bin.sh")"
[ "${RESOLVED%%|*}" = "$BIN/hq" ] && pass "resolver falls through unsafe dirs to the safe one" \
  || fail "resolver picked ${RESOLVED%%|*}"
# The fallback dir is appended, so tools already on PATH keep precedence.
[ "${RESOLVED#*|}" = "/usr/bin:/bin:$BIN" ] && pass "fallback dir is appended to PATH, not prepended" \
  || fail "PATH after fallback is ${RESOLVED#*|}"

# feedback_746a422a: the HQ desktop app installs hq in its own toolchain
# (~/Library/Application Support/Indigo HQ/toolchain/npm-global/bin), with node
# in toolchain/node/bin. The fixed list must include that path, and an hq taken
# from a toolchain npm-global/bin must get the toolchain node appended to PATH.
grep -F 'HQ_BIN_DEFAULT_DIRS' "$RESOLVER_SRC" | grep -qF '$HOME/Library/Application Support/Indigo HQ/toolchain/npm-global/bin' \
  && pass "resolver searches the HQ app toolchain npm-global bin" \
  || fail "resolver default dirs omit the HQ app toolchain npm-global bin"
TC_ROOT="$TMP/app support/Indigo HQ/toolchain"
mkdir -p "$TC_ROOT/npm-global/bin" "$TC_ROOT/node/bin"
cp "$BIN/hq" "$TC_ROOT/npm-global/bin/hq"
printf '#!/bin/sh\nexit 0\n' > "$TC_ROOT/node/bin/node"
chmod 755 "$TC_ROOT/npm-global/bin" "$TC_ROOT/node/bin" "$TC_ROOT/npm-global/bin/hq" "$TC_ROOT/node/bin/node"
TC_LIB="$TMP/toolchain-lib"; install_resolver "$TC_LIB" "$TMP/no-hq:$TC_ROOT/npm-global/bin"
RESOLVED="$(env -u HQ_CLI_BIN -u HQ_CLI_FALLBACK_DIRS PATH="/usr/bin:/bin" bash -c \
  '. "$1"; resolve_hq_bin; printf "%s|%s" "$HQ_BIN" "$PATH"' _ "$TC_LIB/core/scripts/lib/resolve-hq-bin.sh")"
[ "${RESOLVED%%|*}" = "$TC_ROOT/npm-global/bin/hq" ] && pass "resolver finds hq in an HQ app toolchain (path with spaces)" \
  || fail "toolchain resolver picked '${RESOLVED%%|*}'"
[ "${RESOLVED#*|}" = "/usr/bin:/bin:$TC_ROOT/npm-global/bin:$TC_ROOT/node/bin" ] \
  && pass "toolchain hq appends the toolchain node bin after its own bin" \
  || fail "PATH after toolchain fallback is ${RESOLVED#*|}"
chmod 757 "$TC_ROOT/node/bin"
RESOLVED="$(env -u HQ_CLI_BIN -u HQ_CLI_FALLBACK_DIRS PATH="/usr/bin:/bin" bash -c \
  '. "$1"; resolve_hq_bin; printf "%s|%s" "$HQ_BIN" "$PATH"' _ "$TC_LIB/core/scripts/lib/resolve-hq-bin.sh")"
[ "${RESOLVED#*|}" = "/usr/bin:/bin:$TC_ROOT/npm-global/bin" ] \
  && pass "an other-writable toolchain node bin is not added to PATH" \
  || fail "PATH after unsafe toolchain node is ${RESOLVED#*|}"
chmod 755 "$TC_ROOT/node/bin"

reset_stub blocked
run_master "$PAYLOAD_ACTIVE" "$PATH_WITH_HQ"
[ "$MRC" = "3" ] && pass "stop_hook_active avoids a second block" || fail "stop_hook_active rc=$MRC"
assert_empty "$MOUT" "stop_hook_active stdout"
assert_contains "$MERR" 'no second Stop block' "stop_hook_active warning"
assert_contains "$MERR" 'lane-a' "stop_hook_active remedy detail"

echo "[2] reminder shims are session-scoped and silent without active lanes"
REMINDER_PAYLOAD_SS='{"session_id":"senior-1","hook_event_name":"SessionStart","engine":"claude"}'
REMINDER_PAYLOAD_UPS='{"session_id":"senior-1","hook_event_name":"UserPromptSubmit","engine":"claude"}'
run_reminder() {
  local wrapper="$1" event="$2" engine="${3:-claude}" cache_home="${4:-$TMP/cache}" \
    root="${5:-$FIX}" payload
  payload="$(jq -nc --arg ev "$event" --arg engine "$engine" '{session_id:"senior-1",hook_event_name:$ev,engine:$engine}')"
  RRC=0
  ROUT="$(printf '%s' "$payload" | env HQ_ROOT="$root" CLAUDE_PROJECT_DIR="$root" \
    XDG_CACHE_HOME="$cache_home" PATH="$PATH_WITH_HQ" bash "$wrapper" "$event" \
    2>"$TMP/reminder-err")" || RRC=$?
  RERR="$(cat "$TMP/reminder-err")"
}

test_now_ms() {
  node -e 'process.stdout.write(String(Number(process.hrtime.bigint() / 1000000n)))'
}

rm -rf "$TMP/cache"
reset_stub no-lanes
run_reminder "$WRAP_SS" SessionStart
[ "$RRC" = "0" ] && pass "not senior of a lane is silent" || fail "not-senior rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "not-senior output"

rm -rf "$TMP/cache"
reset_stub terminal
run_reminder "$WRAP_UPS" UserPromptSubmit
[ "$RRC" = "0" ] && pass "terminal-only lanes are silent" || fail "terminal-only rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "terminal-only output"

rm -rf "$TMP/cache"
reset_stub no-lanes
run_reminder "$WRAP_UPS" UserPromptSubmit codex
[ "$RRC" = "0" ] && pass "Codex reminder path passes" || fail "Codex reminder rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "Codex reminder output"
contains "$(cat "$STUB_LOG")" '--engine codex' && pass "Codex reminder forwards engine" || fail "Codex reminder engine was not forwarded"

rm -rf "$TMP/cache"
reset_stub no-lanes
run_reminder "$WRAP_UPS" UserPromptSubmit grok
[ "$RRC" = "0" ] && pass "Grok reminder path passes" || fail "Grok reminder rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "Grok reminder output"
contains "$(cat "$STUB_LOG")" '--engine grok' && pass "Grok reminder forwards engine" || fail "Grok reminder engine was not forwarded"

rm -rf "$TMP/cache"
reset_stub active-a
run_reminder "$WRAP_SS" SessionStart
[ "$RRC" = "0" ] && pass "active lane reminder exits 0" || fail "active lane rc=$RRC stderr=$RERR"
assert_contains "$ROUT" 'CLI-REMINDER' "active lane reminder text"
assert_contains "$ROUT" 'lane-a' "active lane id"
ACTIVE_CONTEXT="$(printf '%s' "$ROUT" | jq -r '.hookSpecificOutput.additionalContext')"
assert_contains "$ACTIVE_CONTEXT" 'Monitor(command="hq runners watch lane-a"' "exact active Monitor call"
contains "$(cat "$STUB_LOG")" 'runners monitor-check --session senior-1 --engine claude --json' \
  && pass "session-scoped JSON command is exact" || fail "session-scoped JSON command was not forwarded"
contains "$(cat "$STUB_ENV_LOG")" '1' && pass "reminder hq calls disable self-update" || fail "reminder did not disable self-update"
MONITOR_CACHE="$(monitor_cache_file "$TMP/cache")"
[ -n "$MONITOR_CACHE" ] && pass "monitor-check result cache is written" || fail "monitor-check result cache was not written"

PROMPT_CALLS_BEFORE="$(stub_call_count)"
run_reminder "$WRAP_UPS" UserPromptSubmit
[ "$RRC" = "0" ] && pass "cached prompt exits 0" || fail "cached prompt rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "cached prompt output"
PROMPT_CALLS_AFTER="$(stub_call_count)"
[ "$PROMPT_CALLS_AFTER" = "$PROMPT_CALLS_BEFORE" ] \
  && pass "cached prompt does not launch hq" || fail "cached prompt launched hq"

SESSION_START_CALLS_BEFORE="$(stub_call_count)"
run_reminder "$WRAP_SS" SessionStart
[ "$RRC" = "0" ] && pass "SessionStart refresh exits 0" || fail "SessionStart refresh rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "SessionStart refresh output"
SESSION_START_CALLS_AFTER="$(stub_call_count)"
[ "$SESSION_START_CALLS_AFTER" = "$((SESSION_START_CALLS_BEFORE + 1))" ] \
  && pass "SessionStart refreshes despite a fresh monitor cache" || fail "SessionStart did not refresh a fresh monitor cache"
make_monitor_cache_stale "$MONITOR_CACHE"
SESSION_START_STALE_CALLS_BEFORE="$(stub_call_count)"
run_reminder "$WRAP_SS" SessionStart
SESSION_START_STALE_CALLS_AFTER="$(stub_call_count)"
[ "$SESSION_START_STALE_CALLS_AFTER" = "$((SESSION_START_STALE_CALLS_BEFORE + 1))" ] \
  && pass "SessionStart refreshes an expired monitor cache" || fail "SessionStart reused an expired monitor cache"

echo "[2a] SessionStart monitor-check timeout is a quiet skip; prompt path still reminds"
rm -rf "$TMP/cache"
reset_stub hang
TIME_START="$(test_now_ms)"
run_reminder "$WRAP_SS" SessionStart
TIME_END="$(test_now_ms)"
TIME_ELAPSED=$((TIME_END - TIME_START))
[ "$RRC" = "0" ] && pass "SessionStart timeout exits 0" \
  || fail "SessionStart timeout rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "SessionStart timeout output"
assert_empty "$RERR" "SessionStart timeout stderr"
[ "$TIME_ELAPSED" -lt 2800 ] && pass "SessionStart timeout returns inside its bound (${TIME_ELAPSED}ms)" \
  || fail "SessionStart timeout exceeded its bound (${TIME_ELAPSED}ms)"
[ -z "$(monitor_cache_file "$TMP/cache")" ] && pass "SessionStart timeout does not write monitor cache" \
  || fail "SessionStart timeout wrote monitor cache"

reset_stub active-a
run_reminder "$WRAP_UPS" UserPromptSubmit
[ "$RRC" = "0" ] && pass "UserPromptSubmit still runs monitor-check and reminder" \
  || fail "UserPromptSubmit reminder rc=$RRC stderr=$RERR"
assert_contains "$ROUT" 'CLI-REMINDER' "UserPromptSubmit reminder after quiet timeout"
assert_contains "$ROUT" 'lane-a' "UserPromptSubmit lane after quiet timeout"
contains "$(cat "$STUB_LOG")" 'runners monitor-check --session senior-1 --engine claude --json' \
  && pass "UserPromptSubmit still checks Monitor state" || fail "UserPromptSubmit skipped Monitor check"
contains "$(cat "$STUB_LOG")" 'runners monitor-check --reminder' \
  && pass "UserPromptSubmit still asks CLI for reminder" || fail "UserPromptSubmit skipped reminder command"

echo "[2aa] named SessionStart timeout mutation is killed"
MUTANT_FIX="$TMP/reminder-timeout-mutant"
mkdir -p "$MUTANT_FIX"
cp -R "$FIX/." "$MUTANT_FIX/"
mkdir -p "$MUTANT_FIX/core/scripts/lib" "$MUTANT_FIX/core/hooks/SessionStart"
cp "$REMINDER_SRC" "$MUTANT_FIX/core/scripts/lib/lanes-senior-monitor.sh"
install_resolver "$MUTANT_FIX" "$TMP/no-hq"
cp "$WRAP_SS" "$MUTANT_FIX/core/hooks/SessionStart/45-lanes-senior-monitor.sh"
sed -i '/# MONITOR_TIMEOUT_MUST_STAY_QUIET/{n;s/exit 0/: # mutant removes the quiet timeout return/;}' \
  "$MUTANT_FIX/core/scripts/lib/lanes-senior-monitor.sh"
# The real 2000ms SessionStart ceiling is timed in [2a]; the mutant only needs
# a timeout, so it runs with a 500ms one.
sed -i 's/session_auto_bind_run_with_timeout --capture-stderr /session_auto_bind_run_with_timeout --timeout-ms 500 --capture-stderr /' \
  "$MUTANT_FIX/core/scripts/lib/lanes-senior-monitor.sh"
grep -q -- '--timeout-ms 500 --capture-stderr' "$MUTANT_FIX/core/scripts/lib/lanes-senior-monitor.sh" \
  || fail "sessionstart_timeout_quiet mutant could not shorten the SessionStart ceiling"
rm -rf "$TMP/mutant-cache"
reset_stub hang
run_reminder "$MUTANT_FIX/core/hooks/SessionStart/45-lanes-senior-monitor.sh" SessionStart claude \
  "$TMP/mutant-cache" "$MUTANT_FIX"
if [ "$RRC" = "0" ] && [ -z "$RERR" ]; then
  fail "mutation sessionstart_timeout_quiet did not go red"
else
  echo "MUTATION_RED: sessionstart_timeout_quiet / timeout restored to generic ERROR and exit 1"
  pass "sessionstart_timeout_quiet"
fi
reset_stub active-a

echo "[2ab] UserPromptSubmit reminder timeout is quiet and does not cache"
# The prompt path's real ceiling is 8000ms. Waiting it out twice cost 16s, so
# these cases run a fixture copy whose only change is a 1000ms ceiling. The
# quiet-timeout branch does not depend on the ceiling's value.
make_fast_ups_fixture() {
  local root="$1"
  make_gate_fixture "$root" "$TMP/no-hq"
  mkdir -p "$root/core/hooks/UserPromptSubmit"
  cp "$WRAP_UPS" "$root/core/hooks/UserPromptSubmit/45-lanes-senior-monitor.sh"
  sed 's/session_auto_bind_run_with_timeout --timeout-ms 8000 /session_auto_bind_run_with_timeout --timeout-ms 1000 /' \
    "$REMINDER_SRC" > "$root/core/scripts/lib/lanes-senior-monitor.sh"
  grep -q -- '--timeout-ms 1000 ' "$root/core/scripts/lib/lanes-senior-monitor.sh" \
    || { echo "make_fast_ups_fixture: could not shorten the prompt ceiling" >&2; exit 1; }
}
REMINDER_FAST_FIX="$TMP/reminder-timeout-fast"
make_fast_ups_fixture "$REMINDER_FAST_FIX"
REMINDER_TIMEOUT_CACHE="$TMP/reminder-timeout-cache"
rm -rf "$REMINDER_TIMEOUT_CACHE"
reset_stub reminder-timeout
run_reminder "$REMINDER_FAST_FIX/core/hooks/UserPromptSubmit/45-lanes-senior-monitor.sh" \
  UserPromptSubmit claude "$REMINDER_TIMEOUT_CACHE" "$REMINDER_FAST_FIX"
[ "$RRC" = "0" ] && pass "UserPromptSubmit reminder timeout exits 0" \
  || fail "UserPromptSubmit reminder timeout rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "UserPromptSubmit reminder timeout output"
assert_empty "$RERR" "UserPromptSubmit reminder timeout stderr"
contains "$(cat "$STUB_LOG")" 'runners monitor-check --reminder' \
  && pass "UserPromptSubmit reminder timeout came from the reminder call" \
  || fail "UserPromptSubmit reminder timeout never reached the reminder call"
[ -z "$(monitor_cache_file "$REMINDER_TIMEOUT_CACHE")" ] && pass "UserPromptSubmit reminder timeout does not write monitor cache" \
  || fail "UserPromptSubmit reminder timeout wrote monitor cache"

REMINDER_TIMEOUT_MUTANT_FIX="$TMP/reminder-timeout-quiet-mutant"
make_fast_ups_fixture "$REMINDER_TIMEOUT_MUTANT_FIX"
sed -i '/# REMINDER_TIMEOUT_MUST_STAY_QUIET/{n;s/exit 0/: # mutant removes the quiet reminder timeout return/;}' \
  "$REMINDER_TIMEOUT_MUTANT_FIX/core/scripts/lib/lanes-senior-monitor.sh"
rm -rf "$TMP/reminder-timeout-mutant-cache"
reset_stub reminder-timeout
run_reminder "$REMINDER_TIMEOUT_MUTANT_FIX/core/hooks/UserPromptSubmit/45-lanes-senior-monitor.sh" \
  UserPromptSubmit claude "$TMP/reminder-timeout-mutant-cache" \
  "$REMINDER_TIMEOUT_MUTANT_FIX"
if [ "$RRC" = "0" ] && [ -z "$RERR" ] && [ -z "$ROUT" ] \
  && [ -z "$(monitor_cache_file "$TMP/reminder-timeout-mutant-cache")" ]; then
  fail "mutation reminder_timeout_quiet did not go red"
else
  echo "MUTATION_RED: reminder_timeout_quiet / reminder timeout restored to generic error path"
  pass "reminder_timeout_quiet"
fi

reset_stub active-a

MONITOR_CACHE="$(monitor_cache_file "$TMP/cache")"
make_monitor_cache_stale "$MONITOR_CACHE"
STALE_CALLS_BEFORE="$(stub_call_count)"
run_reminder "$WRAP_UPS" UserPromptSubmit
[ "$RRC" = "0" ] && pass "stale cache prompt exits 0" || fail "stale cache prompt rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "stale cache prompt output"
STALE_CALLS_AFTER="$(stub_call_count)"
[ "$STALE_CALLS_AFTER" = "$((STALE_CALLS_BEFORE + 1))" ] \
  && pass "stale cache relaunches hq" || fail "stale cache did not relaunch hq"

UNCHANGED_LANE_CALLS_BEFORE="$(stub_call_count)"
run_reminder "$WRAP_UPS" UserPromptSubmit
[ "$RRC" = "0" ] && pass "refreshed seen lanes remain cacheable" || fail "refreshed seen lanes rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "refreshed seen lanes output"
UNCHANGED_LANE_CALLS_AFTER="$(stub_call_count)"
[ "$UNCHANGED_LANE_CALLS_AFTER" = "$UNCHANGED_LANE_CALLS_BEFORE" ] \
  && pass "empty reminder cache avoids repeated hq launch" || fail "empty reminder cache relaunched hq"

make_monitor_cache_stale "$(monitor_cache_file "$TMP/cache")"
write_mode active-b
NEW_LANE_CALLS_BEFORE="$(stub_call_count)"
run_reminder "$WRAP_UPS" UserPromptSubmit
[ "$RRC" = "0" ] && pass "new lane after cache expiry exits 0" || fail "new lane after expiry rc=$RRC stderr=$RERR"
assert_contains "$ROUT" 'lane-b' "new lane after expiry id"
assert_not_contains "$ROUT" 'lane-a' "new lane after expiry does not repeat old lane"
NEW_LANE_CONTEXT="$(printf '%s' "$ROUT" | jq -r '.hookSpecificOutput.additionalContext')"
assert_contains "$NEW_LANE_CONTEXT" 'Monitor(command="hq runners watch lane-b"' "exact new-lane Monitor call"
NEW_LANE_CALLS_AFTER="$(stub_call_count)"
[ "$NEW_LANE_CALLS_AFTER" = "$((NEW_LANE_CALLS_BEFORE + 2))" ] \
  && pass "new lane refresh launches monitor-check and reminder" || fail "new lane refresh call count was $NEW_LANE_CALLS_AFTER"

MONITOR_CACHE="$(monitor_cache_file "$TMP/cache")"
printf '%s\n' 'not-json' > "$MONITOR_CACHE"
write_mode active-b
UNREADABLE_CALLS_BEFORE="$(stub_call_count)"
run_reminder "$WRAP_UPS" UserPromptSubmit
[ "$RRC" = "0" ] && pass "unreadable cache refresh exits 0" || fail "unreadable cache rc=$RRC stderr=$RERR"
assert_empty "$ROUT" "unreadable cache output"
UNREADABLE_CALLS_AFTER="$(stub_call_count)"
[ "$UNREADABLE_CALLS_AFTER" = "$((UNREADABLE_CALLS_BEFORE + 1))" ] \
  && pass "unreadable cache refreshes hq" || fail "unreadable cache did not refresh hq"

rm -rf "$TMP/cache"
: > "$TMP/cache"
reset_stub no-lanes
run_reminder "$WRAP_SS" SessionStart
[ "$RRC" -ne 0 ] && pass "monitor cache write failure is non-zero" || fail "monitor cache write failure passed"
assert_empty "$ROUT" "monitor cache write failure output"
assert_contains "$RERR" 'monitor-check cache' "monitor cache write failure stderr"

rm -rf "$TMP/cache"
reset_stub no-lanes
make_reminder_fixture "$TMP/rem-none" "$TMP/no-hq"
RRC=0
ROUT="$(printf '%s' '{"session_id":"senior-1","hook_event_name":"SessionStart","engine":"claude"}' | \
  env HQ_ROOT="$FIX" CLAUDE_PROJECT_DIR="$FIX" XDG_CACHE_HOME="$TMP/cache" PATH="$PATH_WITHOUT_HQ" \
  HQ_CLI_BIN="$BIN/hq" HQ_CLI_FALLBACK_DIRS="$BIN" \
  bash "$TMP/rem-none/core/hooks/SessionStart/45-lanes-senior-monitor.sh" SessionStart 2>"$TMP/reminder-missing-err")" || RRC=$?
RERR="$(cat "$TMP/reminder-missing-err")"
[ "$RRC" -ne 0 ] && pass "missing hq reminder is non-zero" || fail "missing hq reminder passed"
assert_empty "$ROUT" "missing hq reminder output"
assert_contains "$RERR" 'hq CLI is missing' "missing hq reminder stderr"
[ "$(stub_call_count)" = "0" ] && pass "reminder ignores HQ_CLI_BIN and HQ_CLI_FALLBACK_DIRS" \
  || fail "reminder executed an env-named hq"

# feedback_26faa03c: the reminder shim uses the same lookup as the Stop gate,
# so hq outside PATH but in an install location is not "missing".
make_reminder_fixture "$TMP/rem-safe" "relbin:$TMP/no-hq:$BIN"
rm -rf "$TMP/cache"
reset_stub no-lanes
RRC=0
ROUT="$(printf '%s' '{"session_id":"senior-1","hook_event_name":"SessionStart","engine":"claude"}' | \
  env HQ_ROOT="$FIX" CLAUDE_PROJECT_DIR="$FIX" XDG_CACHE_HOME="$TMP/cache" PATH="$PATH_WITHOUT_HQ" \
  bash "$TMP/rem-safe/core/hooks/SessionStart/45-lanes-senior-monitor.sh" SessionStart 2>"$TMP/reminder-fallback-err")" || RRC=$?
RERR="$(cat "$TMP/reminder-fallback-err")"
[ "$RRC" = "0" ] && pass "reminder uses hq from an install location" || fail "reminder fallback rc=$RRC stderr=$RERR"
assert_empty "$RERR" "reminder fallback stderr"
[ "$(stub_call_count)" -ge 1 ] && pass "reminder fallback ran monitor-check" || fail "reminder fallback did not call hq"

rm -rf "$TMP/cache"
reset_stub no-lanes
make_reminder_fixture "$TMP/rem-gw" "$GW_DIR"
RRC=0
ROUT="$(printf '%s' '{"session_id":"senior-1","hook_event_name":"SessionStart","engine":"claude"}' | \
  env HQ_ROOT="$FIX" CLAUDE_PROJECT_DIR="$FIX" XDG_CACHE_HOME="$TMP/cache" PATH="$PATH_WITHOUT_HQ" \
  bash "$TMP/rem-gw/core/hooks/SessionStart/45-lanes-senior-monitor.sh" SessionStart 2>"$TMP/reminder-gw-err")" || RRC=$?
RERR="$(cat "$TMP/reminder-gw-err")"
[ "$RRC" -ne 0 ] && pass "reminder skips hq in an other-writable dir" || fail "reminder ran hq from an other-writable dir"
assert_contains "$RERR" 'hq CLI is missing' "reminder unsafe-dir stderr"
[ "$(stub_call_count)" = "0" ] && pass "reminder did not execute the unsafe hq" || fail "reminder executed the unsafe hq"

# Real hq installs are `#!/usr/bin/env node` scripts. The resolver appends the
# fallback directory to PATH so the interpreter installed beside hq is found.
FALLBACK_ENVNODE="$TMP/fallback-envnode"
mkdir -p "$FALLBACK_ENVNODE"
printf '%s\n' '#!/bin/bash' 'exec /bin/bash "$@"' > "$FALLBACK_ENVNODE/hq-fallback-interp"
printf '%s\n' '#!/usr/bin/env hq-fallback-interp' "exec \"$BIN/hq\" \"\$@\"" > "$FALLBACK_ENVNODE/hq"
chmod 755 "$FALLBACK_ENVNODE" "$FALLBACK_ENVNODE/hq-fallback-interp" "$FALLBACK_ENVNODE/hq"
make_reminder_fixture "$TMP/rem-envnode" "$FALLBACK_ENVNODE"
env PATH="$PATH_WITHOUT_HQ" bash -c 'command -v hq-fallback-interp >/dev/null 2>&1' \
  && fail "fallback fixture PATH exposes the hq interpreter" || pass "fallback fixture PATH lacks the hq interpreter"
rm -rf "$TMP/cache"
reset_stub no-lanes
RRC=0
ROUT="$(printf '%s' '{"session_id":"senior-1","hook_event_name":"SessionStart","engine":"claude"}' | \
  env HQ_ROOT="$FIX" CLAUDE_PROJECT_DIR="$FIX" XDG_CACHE_HOME="$TMP/cache" PATH="$PATH_WITHOUT_HQ" \
  bash "$TMP/rem-envnode/core/hooks/SessionStart/45-lanes-senior-monitor.sh" SessionStart 2>"$TMP/reminder-envnode-err")" || RRC=$?
RERR="$(cat "$TMP/reminder-envnode-err")"
[ "$RRC" = "0" ] && pass "reminder runs an env-shebang hq from an install location" || fail "reminder env-shebang rc=$RRC stderr=$RERR"
[ "$(stub_call_count)" -ge 1 ] && pass "reminder env-shebang hq ran monitor-check" || fail "reminder env-shebang hq did not call hq"

reset_stub pass
run_master "$PAYLOAD_PASS" "$PATH_WITHOUT_HQ" "" "$TMP/rem-envnode"
case "$MERR$MOUT" in
  *'hq CLI is missing'*|*'"decision":"block"'*) fail "Stop gate could not run an env-shebang hq: $MERR $MOUT" ;;
  *) pass "Stop gate runs an env-shebang hq from an install location" ;;
esac

# One lookup: both shims source the shared resolver and define no copy.
for shim in "$STOP_SRC" "$REMINDER_SRC"; do
  contains "$(cat "$shim")" 'resolve-hq-bin.sh' && pass "$(basename "$shim") sources resolve-hq-bin.sh" \
    || fail "$(basename "$shim") does not source resolve-hq-bin.sh"
  grep -q '^resolve_hq_bin() {' "$shim" && fail "$(basename "$shim") defines its own resolve_hq_bin" \
    || pass "$(basename "$shim") has no private resolver"
done
contains "$(cat "$RESOLVER_SRC")" '/usr/bin:/bin" # HQ_BIN_DEFAULT_DIRS' && pass "default fallback list includes /usr/bin and /bin" \
  || fail "default fallback list lacks /usr/bin or /bin"

rm -rf "$TMP/cache"
reset_stub error
run_reminder "$WRAP_UPS" UserPromptSubmit
[ "$RRC" -ne 0 ] && pass "monitor-check error is non-zero" || fail "monitor-check error passed"
assert_empty "$ROUT" "monitor-check error output"
assert_contains "$RERR" 'monitor-check --session returned exit 3' "monitor-check error stderr"

echo "[2b] master-hook sibling isolation"
SIBLING_FIX="$TMP/reminder-master"
mkdir -p "$SIBLING_FIX/.claude/hooks" "$SIBLING_FIX/core/hooks/SessionStart" \
  "$SIBLING_FIX/core/scripts/lib"
cp "$AUTO_BIND_SRC" "$SIBLING_FIX/core/scripts/lib/session-auto-bind.sh"
cp "$MASTER_SRC" "$SIBLING_FIX/.claude/hooks/master-hook.sh"
cp "$PROBE_SRC" "$SIBLING_FIX/.claude/hooks/hook-timeout-probe.sh"
cp "$ADAPTER_CORE_SRC" "$SIBLING_FIX/core/scripts/lib/hook-adapter-core.sh"
cp "$GATE_SRC" "$SIBLING_FIX/.claude/hooks/hook-gate.sh"
cp "$FIX/.claude/hooks/hook-registry.json" "$SIBLING_FIX/.claude/hooks/hook-registry.json"
cp "$REMINDER_SRC" "$SIBLING_FIX/core/scripts/lib/lanes-senior-monitor.sh"
install_resolver "$SIBLING_FIX" "$TMP/no-hq"
cp "$WRAP_SS" "$SIBLING_FIX/core/hooks/SessionStart/45-lanes-senior-monitor.sh"
# An unrelated lane record keeps the store non-empty, so the shim passes the
# NO_LANE_STORE fast exit and the session-scoped guard mutated in [2c] runs.
mkdir -p "$SIBLING_FIX/workspace/lanes/lanes"
printf '%s\n' '{"lane_id":"unrelated-lane","state":"running","senior":{"kind":"session","id":"other-senior"}}' \
  > "$SIBLING_FIX/workspace/lanes/lanes/unrelated-lane.json"
cat > "$SIBLING_FIX/core/hooks/SessionStart/99-sibling.sh" <<'SH'
#!/usr/bin/env bash
cat >/dev/null 2>&1 || true
jq -nc '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:"SIBLING-OK"}}'
SH
chmod +x "$SIBLING_FIX/.claude/hooks/master-hook.sh" \
  "$SIBLING_FIX/core/hooks/SessionStart/45-lanes-senior-monitor.sh" \
  "$SIBLING_FIX/core/hooks/SessionStart/99-sibling.sh"
reset_stub no-lanes
MRC=0
MOUT="$(printf '%s' '{"session_id":"senior-1","hook_event_name":"SessionStart","engine":"claude"}' | \
  env HQ_ROOT="$SIBLING_FIX" CLAUDE_PROJECT_DIR="$SIBLING_FIX" HOME="$TMP/test-home" \
  HQ_ALLOW_HQ_WORKTREE=1 HQ_HOOK_TIMEOUT_SENTRY=0 PATH="$PATH_WITH_HQ" \
  bash "$SIBLING_FIX/.claude/hooks/master-hook.sh" SessionStart 2>"$TMP/sibling-err")" || MRC=$?
MERR="$(cat "$TMP/sibling-err")"
[ "$MRC" = "0" ] && pass "master preserves sibling with no active lanes" || fail "master sibling rc=$MRC stderr=$MERR"
assert_contains "$MOUT" 'SIBLING-OK' "master sibling output"
assert_not_contains "$MOUT" 'CLI-REMINDER' "master no-lane reminder silence"

echo "[2c] named master sibling mutation"
REM_MUT="$TMP/mutation-reminder-master-sibling.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# EMPTY_SESSION_GUARD_MUST_STAY_QUIET/{n;s/\[ "$SESSION_LANE_STATUS" -eq 1 \] \&\& exit 0/exit 1;/;}' "$REM_MUT"
MUT_SIBLING_FIX="$TMP/reminder-master-mut"
mkdir -p "$MUT_SIBLING_FIX"
cp -R "$SIBLING_FIX/." "$MUT_SIBLING_FIX/"
cp "$REM_MUT" "$MUT_SIBLING_FIX/core/scripts/lib/lanes-senior-monitor.sh"
reset_stub no-lanes
MUT_MRC=0
MUT_MOUT="$(printf '%s' "$REMINDER_PAYLOAD_SS" | \
  env HQ_ROOT="$MUT_SIBLING_FIX" CLAUDE_PROJECT_DIR="$MUT_SIBLING_FIX" HOME="$TMP/test-home" \
  HQ_ALLOW_HQ_WORKTREE=1 HQ_HOOK_TIMEOUT_SENTRY=0 PATH="$PATH_WITH_HQ" \
  bash "$MUT_SIBLING_FIX/.claude/hooks/master-hook.sh" SessionStart 2>"$TMP/mut-sibling-err")" || MUT_MRC=$?
if [ "$MUT_MRC" = "0" ] && contains "$MUT_MOUT" 'SIBLING-OK'; then
  fail "mutation reminder_master_sibling did not go red"
else
  echo "MUTATION_RED: reminder_master_sibling / child failure isolation"
  pass "reminder_master_sibling"
fi

echo "[3] Codex/Grok adapter Stop dispatch forwards no-Monitor engines"
ADAPT="$TMP/adapter-fixture"
mkdir -p "$ADAPT/.claude/hooks" "$ADAPT/.codex/hooks" "$ADAPT/.grok/hooks" "$ADAPT/core/scripts/lib"
cp "$SRC/core/scripts/tests/fixtures/us027-retired/.codex/hooks/hq-codex-hook-adapter.sh" "$ADAPT/.codex/hooks/"
cp "$SRC/core/scripts/tests/fixtures/us027-retired/.grok/hooks/hq-grok-hook-adapter.sh" "$ADAPT/.grok/hooks/"
cp "$GATE_SRC" "$ADAPT/.claude/hooks/hook-gate.sh"
cp "$STOP_SRC" "$ADAPT/.claude/hooks/lanes-senior-monitor-stop-gate.sh"
install_resolver "$ADAPT" "$TMP/no-hq"
cp "$SRC/core/scripts/hook-lib.sh" "$ADAPT/core/scripts/hook-lib.sh"
cp "$SRC/core/scripts/lib/hook-adapter-core.sh" "$ADAPT/core/scripts/lib/hook-adapter-core.sh"
mkdir -p "$ADAPT/workspace/lanes/lanes"
printf '%s\n' '{"lane_id":"fixture-lane","state":"running","senior":{"kind":"session","id":"senior-1"}}' \
  > "$ADAPT/workspace/lanes/lanes/fixture-lane.json"
jq -n '{hooks:{}}' > "$ADAPT/.claude/settings.json"
jq -n '{hooks:{Stop:[{matcher:"",hooks:[{id:"lanes-senior-monitor-stop-gate",script:".claude/hooks/lanes-senior-monitor-stop-gate.sh",timeout:30,gated:true}]}]}}' \
  > "$ADAPT/.claude/hooks/hook-registry.json"

reset_stub pass
ARC=0
AOUT="$(printf '%s' '{"hook_event_name":"Stop","session_id":"senior-1","cwd":"'"$ADAPT"'"}' | env HQ_ROOT="$ADAPT" CLAUDE_PROJECT_DIR="$ADAPT" HOME="$TMP/home" HQ_HOOK_TIMEOUT_SENTRY=0 PATH="$PATH_WITH_HQ" bash "$ADAPT/.codex/hooks/hq-codex-hook-adapter.sh")" || ARC=$?
[ "$ARC" = "0" ] && pass "Codex Stop adapter returns 0" || fail "Codex adapter rc=$ARC output=$AOUT"
contains "$(cat "$STUB_LOG")" '--engine codex' && pass "Codex adapter forwards --engine codex" || fail "Codex adapter did not forward engine"

reset_stub blocked
ARC=0
AOUT="$(printf '%s' '{"hook_event_name":"Stop","session_id":"senior-1","cwd":"'"$ADAPT"'"}' | env HQ_ROOT="$ADAPT" CLAUDE_PROJECT_DIR="$ADAPT" HOME="$TMP/home" HQ_HOOK_TIMEOUT_SENTRY=0 PATH="$PATH_WITH_HQ" bash "$ADAPT/.codex/hooks/hq-codex-hook-adapter.sh")" || ARC=$?
[ "$ARC" = "0" ] && pass "Codex uncovered lanes remain advisory" || fail "Codex uncovered lanes rc=$ARC output=$AOUT"
assert_empty "$AOUT" "Codex uncovered lanes do not emit a Claude block"

reset_stub pass
ARC=0
AOUT="$(printf '%s' '{"hookEventName":"Stop","sessionId":"senior-1","cwd":"'"$ADAPT"'"}' | env HQ_ROOT="$ADAPT" CLAUDE_PROJECT_DIR="$ADAPT" HOME="$TMP/home" HQ_HOOK_TIMEOUT_SENTRY=0 PATH="$PATH_WITH_HQ" bash "$ADAPT/.grok/hooks/hq-grok-hook-adapter.sh")" || ARC=$?
[ "$ARC" = "0" ] && pass "Grok Stop adapter returns 0" || fail "Grok adapter rc=$ARC output=$AOUT"
contains "$(cat "$STUB_LOG")" '--engine grok' && pass "Grok adapter forwards --engine grok" || fail "Grok adapter did not forward engine"

reset_stub blocked
ARC=0
AOUT="$(printf '%s' '{"hookEventName":"Stop","sessionId":"senior-1","cwd":"'"$ADAPT"'"}' | env HQ_ROOT="$ADAPT" CLAUDE_PROJECT_DIR="$ADAPT" HOME="$TMP/home" HQ_HOOK_TIMEOUT_SENTRY=0 PATH="$PATH_WITH_HQ" bash "$ADAPT/.grok/hooks/hq-grok-hook-adapter.sh")" || ARC=$?
[ "$ARC" = "0" ] && pass "Grok uncovered lanes remain advisory" || fail "Grok uncovered lanes rc=$ARC output=$AOUT"
assert_empty "$AOUT" "Grok uncovered lanes do not emit a Claude block"

echo "[4] Stop registry sequencing preserves later security reasons"
assert_stop_order() {
  jq -e '
    .hooks.Stop[0].hooks | map(.id) as $ids
    | (($ids | index("lanes-senior-monitor-stop-gate")) > ($ids | index("enforce-capability-link-render")))
      and (($ids | index("lanes-senior-monitor-stop-gate")) > ($ids | index("enforce-humanize-before-send")))
  ' "$1" >/dev/null 2>&1
}
if assert_stop_order "$REGISTRY_SRC"; then
  pass "lane Stop hook runs after later security guards"
else
  fail "lane Stop hook ordering does not preserve later security guards"
fi
REGISTRY_MUT="$TMP/mutation-stop-order.json"
jq '
  .hooks.Stop[0].hooks = ([.hooks.Stop[0].hooks[] | select(.id == "lanes-senior-monitor-stop-gate")] + [.hooks.Stop[0].hooks[] | select(.id != "lanes-senior-monitor-stop-gate")])
' "$REGISTRY_SRC" > "$REGISTRY_MUT"
if assert_stop_order "$REGISTRY_MUT"; then
  fail "mutation stop_order did not go red"
else
  echo "MUTATION_RED: stop_order / lane gate before later security guards"
  pass "stop_order"
fi

echo "[5] Named mutations are watched red"
mutate_and_run() {
  local name="$1" source="$2" payload="$3" path_env="$4" engine="$5"; shift 5
  local mut="$TMP/mutation-$name.sh"
  cp "$source" "$mut"
  "$@" "$mut"
  run_direct "$mut" "$payload" "$path_env" "$engine"
}

REM_MUT="$TMP/mutation-monitor-cache-hit.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# CACHE_HIT_MUST_SKIP_MONITOR_CHECK/{n;s/-eq 0/-eq 1/;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
reset_stub active-a
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
CACHE_HIT_CALLS_BEFORE="$(stub_call_count)"
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
CACHE_HIT_CALLS_AFTER="$(stub_call_count)"
if [ "$CACHE_HIT_CALLS_AFTER" = "$CACHE_HIT_CALLS_BEFORE" ]; then
  fail "mutation monitor_cache_hit did not go red"
else
  echo "MUTATION_RED: monitor_cache_hit / warm UserPromptSubmit must skip hq"
  pass "monitor_cache_hit"
fi

REM_MUT="$TMP/mutation-monitor-cache-reminder.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# CACHE_HIT_MUST_REUSE_REMINDER/{n;s/-eq 1/-eq 0/;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
reset_stub active-a
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
rm -f "$TMP/direct-cache/hq-cli/lanes-senior-monitor/senior-1.seen.json"
CACHE_REMINDER_CALLS_BEFORE="$(stub_call_count)"
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
CACHE_REMINDER_CALLS_AFTER="$(stub_call_count)"
if [ "$CACHE_REMINDER_CALLS_AFTER" = "$CACHE_REMINDER_CALLS_BEFORE" ]; then
  fail "mutation monitor_cache_reminder did not go red"
else
  echo "MUTATION_RED: monitor_cache_reminder / warm prompt must reuse reminder text"
  pass "monitor_cache_reminder"
fi

REM_MUT="$TMP/mutation-monitor-cache-stale.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# STALE_CACHE_MUST_REFRESH/{n;s/-lt/-ge/;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
reset_stub active-a
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
make_monitor_cache_stale "$(monitor_cache_file "$TMP/direct-cache")"
CACHE_STALE_CALLS_BEFORE="$(stub_call_count)"
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
CACHE_STALE_CALLS_AFTER="$(stub_call_count)"
if [ "$CACHE_STALE_CALLS_AFTER" = "$CACHE_STALE_CALLS_BEFORE" ]; then
  echo "MUTATION_RED: monitor_cache_stale / stale result must relaunch hq"
  pass "monitor_cache_stale"
else
  fail "mutation monitor_cache_stale did not go red"
fi

REM_MUT="$TMP/mutation-monitor-cache-no-new-lane.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/or (\.reminder | type) != "string"/a\      or (((.result.uncovered_lane_ids | length) > 0) and ((.reminder | length) == 0))' "$REM_MUT"
rm -rf "$TMP/direct-cache"
reset_stub active-a
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
make_monitor_cache_stale "$(monitor_cache_file "$TMP/direct-cache")"
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
NO_NEW_LANE_CALLS_BEFORE="$(stub_call_count)"
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
NO_NEW_LANE_CALLS_AFTER="$(stub_call_count)"
if [ "$NO_NEW_LANE_CALLS_AFTER" = "$NO_NEW_LANE_CALLS_BEFORE" ]; then
  fail "mutation monitor_cache_no_new_lane did not go red"
else
  echo "MUTATION_RED: monitor_cache_no_new_lane / empty reminder refresh must remain valid"
  pass "monitor_cache_no_new_lane"
fi

REM_MUT="$TMP/mutation-monitor-cache-session-start.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i 's/    UserPromptSubmit) ;;/    SessionStart|UserPromptSubmit) ;;/;' "$REM_MUT"
rm -rf "$TMP/direct-cache"
reset_stub active-a
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
CACHE_SESSION_START_CALLS_BEFORE="$(stub_call_count)"
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
CACHE_SESSION_START_CALLS_AFTER="$(stub_call_count)"
if [ "$CACHE_SESSION_START_CALLS_AFTER" = "$((CACHE_SESSION_START_CALLS_BEFORE + 1))" ]; then
  pass "SessionStart refreshes rather than reusing a fresh result"
else
  fail "SessionStart reused a fresh monitor-check result"
fi
MUTANT_CALLS_BEFORE="$(stub_call_count)"
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
MUTANT_CALLS_AFTER="$(stub_call_count)"
if [ "$MUTANT_CALLS_AFTER" = "$MUTANT_CALLS_BEFORE" ]; then
  echo "MUTATION_RED: monitor_cache_session_start / SessionStart must bypass fresh cache"
  pass "monitor_cache_session_start"
else
  fail "mutation monitor_cache_session_start did not go red"
fi

REM_MUT="$TMP/mutation-monitor-cache-new-lane.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i 's/--argjson new "$NEW_UNCOVERED_IDS"/--argjson new "[]"/' "$REM_MUT"
rm -rf "$TMP/direct-cache"
reset_stub active-a
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
make_monitor_cache_stale "$(monitor_cache_file "$TMP/direct-cache")"
write_mode active-b
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
if [ "$DRC" = "0" ] && contains "$DOUT" 'lane-b'; then
  fail "mutation monitor_cache_new_lane did not go red"
else
  echo "MUTATION_RED: monitor_cache_new_lane / expired cache must recommend new lane"
  pass "monitor_cache_new_lane"
fi

REM_MUT="$TMP/mutation-monitor-cache-unreadable.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# STALE_OR_UNREADABLE_CACHE_MUST_REFRESH/{n;s/return 0/CACHE_HIT=1; return 0/;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
reset_stub active-a
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
printf '%s\n' 'not-json' > "$(monitor_cache_file "$TMP/direct-cache")"
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
if [ "$DRC" = "0" ] && [ -z "$DOUT" ]; then
  fail "mutation monitor_cache_unreadable did not go red"
else
  echo "MUTATION_RED: monitor_cache_unreadable / unreadable cache must refresh"
  pass "monitor_cache_unreadable"
fi

REM_MUT="$TMP/mutation-monitor-cache-write.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# MONITOR_CACHE_WRITE_MUST_FAIL_LOUDLY/{n;s/write_monitor_cache "$reminder" || exit 1/write_monitor_cache "$reminder" || true/;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
: > "$TMP/direct-cache"
reset_stub no-lanes
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
if [ "$DRC" -ne 0 ]; then
  fail "mutation monitor_cache_write did not go red"
else
  echo "MUTATION_RED: monitor_cache_write / cache failure must remain loud"
  pass "monitor_cache_write"
fi

REM_MUT="$TMP/mutation-reminder-no-senior.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# ACTIVE_LANES_EMPTY_MUST_STAY_SILENT/{n;s/exit 0/exit 1;/;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
write_mode no-lanes
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
if [ "$DRC" = "0" ] && [ -z "$DOUT" ] && [ -z "$DERR" ]; then
  fail "mutation reminder_no_senior did not go red"
else
  echo "MUTATION_RED: reminder_no_senior / empty active lane set"
  pass "reminder_no_senior"
fi

REM_MUT="$TMP/mutation-reminder-terminal-only.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# ACTIVE_LANES_EMPTY_MUST_STAY_SILENT/{n;s/exit 0/exit 1;/;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
write_mode terminal
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
if [ "$DRC" = "0" ] && [ -z "$DOUT" ] && [ -z "$DERR" ]; then
  fail "mutation reminder_terminal_only did not go red"
else
  echo "MUTATION_RED: reminder_terminal_only / terminal active-lane filter"
  pass "reminder_terminal_only"
fi

REM_MUT="$TMP/mutation-reminder-active.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# ACTIVE_LANE_REMINDER_RETURN/{n;s/jq -nc/: # mutated active reminder/;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
write_mode active-a
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
if [ "$DRC" = "0" ] && contains "$DOUT" 'lane-a'; then
  fail "mutation reminder_active did not go red"
else
  echo "MUTATION_RED: reminder_active / active-lane additionalContext"
  pass "reminder_active"
fi

REM_MUT="$TMP/mutation-reminder-repeat.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# SEEN_LANE_MUST_SUPPRESS_REPEATS/{n;s/exit 0/exit 1;/;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
write_mode active-a
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
if [ "$DRC" = "0" ] && [ -z "$DOUT" ] && [ -z "$DERR" ]; then
  fail "mutation reminder_repeat did not go red"
else
  echo "MUTATION_RED: reminder_repeat / per-session seen lane cache"
  pass "reminder_repeat"
fi

REM_MUT="$TMP/mutation-reminder-new-lane.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i 's/--argjson new "$NEW_UNCOVERED_IDS"/--argjson new "[]"/' "$REM_MUT"
rm -rf "$TMP/direct-cache"
write_mode active-a
run_direct "$REMINDER_SRC" "$REMINDER_PAYLOAD_SS" "$PATH_WITH_HQ" claude
write_mode active-b
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
if [ "$DRC" = "0" ] && contains "$DOUT" 'lane-b' && ! contains "$DOUT" 'lane-a'; then
  fail "mutation reminder_new_lane did not go red"
else
  echo "MUTATION_RED: reminder_new_lane / new lane Monitor recommendation"
  pass "reminder_new_lane"
fi

REM_MUT="$TMP/mutation-reminder-missing-hq.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# MISSING_HQ_MUST_STAY_STDERR_ONLY/{n;s/printf /: # mutated missing hq /;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
write_mode no-lanes
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_SS" "$PATH_WITHOUT_HQ" claude
if [ "$DRC" = "0" ] || [ -n "$DOUT" ] || contains "$DERR" 'hq CLI is missing'; then
  fail "mutation reminder_missing_hq did not go red"
else
  echo "MUTATION_RED: reminder_missing_hq / stderr-only failure"
  pass "reminder_missing_hq"
fi

REM_MUT="$TMP/mutation-reminder-monitor-error.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i '/# MONITOR_CHECK_ERROR_MUST_STAY_STDERR_ONLY/{n;s/report_hq_error /: # mutated monitor error /;}' "$REM_MUT"
rm -rf "$TMP/direct-cache"
write_mode error
run_direct "$REM_MUT" "$REMINDER_PAYLOAD_UPS" "$PATH_WITH_HQ" claude
if [ "$DRC" -ne 0 ] && [ -z "$DOUT" ] && contains "$DERR" 'monitor-check --session returned exit 3'; then
  fail "mutation reminder_monitor_error did not go red"
else
  echo "MUTATION_RED: reminder_monitor_error / stderr-only CLI error"
  pass "reminder_monitor_error"
fi

write_mode blocked
mutate_and_run blocked_exit "$STOP_SRC" "$PAYLOAD_PASS" "$PATH_WITH_HQ" claude \
  sed -i '/# UNCOVERED_BLOCK_RETURN/{n;s/return 0/return 2;/;}'
write_mode blocked
if [ "$DRC" = "0" ]; then fail "mutation blocked_exit did not go red"; else echo "MUTATION_RED: blocked_exit / uncovered block return"; pass "blocked_exit"; fi

write_mode pass
mutate_and_run pass_exit "$STOP_SRC" "$PAYLOAD_PASS" "$PATH_WITH_HQ" claude \
  sed -i '/# PASS_RESULT_RETURN/{n;s/exit 0/exit 2;/;}'
if [ "$DRC" = "0" ] && [ -z "$DOUT" ] && [ -z "$DERR" ]; then fail "mutation pass_exit did not go red"; else echo "MUTATION_RED: pass_exit / success return"; pass "pass_exit"; fi

write_mode error
mutate_and_run error_fail_open "$STOP_SRC" "$PAYLOAD_PASS" "$PATH_WITH_HQ" claude \
  sed -i '/# CLAUDE_ERROR_FAIL_CLOSED_RETURN/{n;s/return 0/return 2;/;}'
if [ "$DRC" = "0" ]; then fail "mutation error_fail_open did not go red"; else echo "MUTATION_RED: error_fail_open / Claude error block"; pass "error_fail_open"; fi

write_mode pass
mutate_and_run missing_hq "$STOP_SRC" "$PAYLOAD_PASS" "$PATH_WITHOUT_HQ" claude \
  sed -i '/# MISSING_HQ_MUST_ERROR/{n;s/gate_error /: # mutated missing hq /;}'
if [ -n "$DOUT" ] && [ "$DRC" = "0" ]; then fail "mutation missing_hq did not go red"; else echo "MUTATION_RED: missing_hq / missing CLI status"; pass "missing_hq"; fi

write_mode blocked
mutate_and_run active_block "$STOP_SRC" "$PAYLOAD_ACTIVE" "$PATH_WITH_HQ" claude \
  sed -i '/# ACTIVE_STOP_MUST_NOT_BLOCK/{n;s/return 3/return 2;/;}'
if [ "$DRC" = "3" ] && [ -z "$DOUT" ]; then fail "mutation active_block did not go red"; else echo "MUTATION_RED: active_block / recursion guard"; pass "active_block"; fi

write_mode pass
mutate_and_run engine_forward "$STOP_SRC" "$PAYLOAD_PASS" "$PATH_WITH_HQ" codex \
  sed -i 's/--engine "\$ENGINE"/--engine claude/'
if contains "$(cat "$STUB_LOG")" '--engine codex'; then fail "mutation engine_forward did not go red"; else echo "MUTATION_RED: engine_forward / adapter engine argument"; pass "engine_forward"; fi

TIMEOUT_TEST="$TMP/timeout-test.sh"
cp "$STOP_SRC" "$TIMEOUT_TEST"
sed -i 's/LANES_MONITOR_CHECK_TIMEOUT_SECONDS=12/LANES_MONITOR_CHECK_TIMEOUT_SECONDS=1/' "$TIMEOUT_TEST"

# The timeout cases below spend their time waiting out real deadlines, so they
# run as parallel groups. Each group gets its own stub mode, call log and env
# log, and its own copies of any PATH fixture it writes; the gate under test
# keeps no other shared state. A group's output and failure count are joined
# in a fixed order, and a group that dies before reporting fails the suite.
PAR_GROUPS=()
start_group() {
  local name="$1" dir="$TMP/par-$1"
  shift
  mkdir -p "$dir"
  (
    STUB_MODE_FILE="$dir/stub-mode"
    STUB_LOG="$dir/stub-args.log"
    STUB_ENV_LOG="$dir/stub-env.log"
    export TEST_STUB_MODE_FILE="$STUB_MODE_FILE" TEST_STUB_LOG="$STUB_LOG" TEST_STUB_ENV_LOG="$STUB_ENV_LOG"
    : > "$STUB_LOG"
    : > "$STUB_ENV_LOG"
    FAIL=0
    "$@"
    printf '%s\n' "$FAIL" > "$dir/fail-count"
  ) > "$dir/out" 2>&1 &
  PAR_GROUPS+=("$name:$!")
}
join_groups() {
  local entry name pid count
  for entry in "${PAR_GROUPS[@]}"; do
    name="${entry%%:*}"
    pid="${entry#*:}"
    wait "$pid" || fail "parallel group $name exited non-zero"
    cat "$TMP/par-$name/out"
    count="$(cat "$TMP/par-$name/fail-count" 2>/dev/null || true)"
    case "$count" in
      ''|*[!0-9]*) fail "parallel group $name did not report a result" ;;
      *) FAIL=$((FAIL + count)) ;;
    esac
  done
  PAR_GROUPS=()
}

gate_path_for() {
  if [ "$1" = perl ]; then printf '%s' "$PATH_WITH_PERL"; else printf '%s' "$PATH_WITH_WATCHDOG"; fi
}

timeout_exit_classification() {
  local path_label="$1" gate_path exit_code
  gate_path="$(gate_path_for "$path_label")"

  reset_stub pass
  run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$gate_path" claude
  [ "$DRC" = "0" ] && pass "$path_label valid JSON pass is allowed" || fail "$path_label pass rc=$DRC stderr=$DERR"
  [ "$(stub_call_count)" = "1" ] && pass "$path_label pass calls hq once" || fail "$path_label pass call count=$(stub_call_count)"

  reset_stub blocked
  run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$gate_path" claude
  [ "$DRC" = "0" ] && pass "$path_label uncovered exit 2 blocks Claude" || fail "$path_label exit 2 rc=$DRC stderr=$DERR"
  assert_contains "$DOUT" '"decision":"block"' "$path_label exit 2 block JSON"
  assert_contains "$DOUT" 'hq runners watch lane-a' "$path_label exit 2 Monitor calls"
  [ "$(stub_call_count)" = "1" ] && pass "$path_label exit 2 calls hq once" || fail "$path_label exit 2 call count=$(stub_call_count)"

  reset_stub exit-124
  run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$gate_path" claude
  [ "$DRC" = "0" ] && pass "$path_label child exit 124 blocks via gate_error" || fail "$path_label exit 124 rc=$DRC stderr=$DERR"
  assert_contains "$DOUT" '"decision":"block"' "$path_label exit 124 block JSON"
  assert_contains "$DERR" 'exited 124' "$path_label child exit 124 detail"
  assert_not_contains "$DERR" 'timed out' "$path_label child exit 124 is not a timeout"
  [ "$(stub_call_count)" = "1" ] && pass "$path_label child exit 124 calls hq once" || fail "$path_label exit 124 call count=$(stub_call_count)"

  for exit_code in 137 143; do
    reset_stub "exit-$exit_code"
    run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$gate_path" claude
    [ "$DRC" = "0" ] && pass "$path_label child exit $exit_code blocks Claude" || fail "$path_label exit $exit_code rc=$DRC stderr=$DERR"
    assert_contains "$DOUT" '"decision":"block"' "$path_label exit $exit_code block JSON"
    assert_contains "$DERR" "exited $exit_code" "$path_label exit $exit_code detail"
    assert_not_contains "$DERR" 'timed out' "$path_label exit $exit_code is not a timeout"
    [ "$(stub_call_count)" = "1" ] && pass "$path_label exit $exit_code calls hq once" || fail "$path_label exit $exit_code call count=$(stub_call_count)"
  done
}

timeout_deadlines() {
  local path_label="$1" gate_path program real
  gate_path="$(gate_path_for "$path_label")"

  reset_stub slow-first-then-pass
  run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$gate_path" claude
  [ "$DRC" = "0" ] && pass "$path_label slow first call then pass is allowed" || fail "$path_label retry rc=$DRC stderr=$DERR"
  [ "$(stub_call_count)" = "2" ] && pass "$path_label deadline retries exactly once" || fail "$path_label retry call count=$(stub_call_count)"

  reset_stub double-hang
  run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$gate_path" claude
  [ "$DRC" = "0" ] && pass "$path_label double deadline fails open" || fail "$path_label double timeout rc=$DRC stderr=$DERR"
  assert_not_contains "$DOUT" '"decision":"block"' "$path_label double timeout stdout"
  assert_contains "$DERR" 'timed out twice (1s each)' "$path_label double timeout warning"
  assert_not_contains "$DOUT$DERR" 'Repair or update hq-cli' "$path_label timeout repair wording"
  [ "$(stub_call_count)" = "2" ] && pass "$path_label double timeout calls hq twice" || fail "$path_label double timeout call count=$(stub_call_count)"

  TIMEOUT_LOG="$TMP/timeout-invoked-$path_label.log"
  cat > "$TMP/timeout-$path_label" <<'SH'
#!/usr/bin/env bash
printf '%s\n' invoked >> "$TIMEOUT_LOG"
exit 99
SH
  chmod +x "$TMP/timeout-$path_label"
  WITH_TIMEOUT="$TMP/with-timeout-bin-$path_label"
  mkdir -p "$WITH_TIMEOUT"
  for program in awk bash cat date env grep head jq mktemp rm sleep tr; do
    real="$(command -v "$program" 2>/dev/null || true)"
    [ -n "$real" ] && ln -sf "$real" "$WITH_TIMEOUT/$program"
  done
  ln -sf "$BIN/hq" "$WITH_TIMEOUT/hq"
  ln -sf "$TMP/timeout-$path_label" "$WITH_TIMEOUT/timeout"
  if [ "$path_label" = perl ]; then ln -sf "$(command -v perl)" "$WITH_TIMEOUT/perl"; fi
  export TIMEOUT_LOG
  : > "$TIMEOUT_LOG"
  reset_stub pass
  run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$WITH_TIMEOUT" claude
  [ "$DRC" = "0" ] && [ ! -s "$TIMEOUT_LOG" ] && pass "$path_label ignores timeout binary on PATH"     || fail "$path_label invoked timeout binary or failed (rc=$DRC log=$(cat "$TIMEOUT_LOG"))"
}

timeout_engine_double_hang() {
  local engine="$1"
  reset_stub double-hang
  run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$PATH_WITH_PERL" "$engine"
  [ "$DRC" = "3" ] && pass "$engine double timeout keeps non-blocking exit 3" || fail "$engine timeout rc=$DRC"
  assert_empty "$DOUT" "$engine double timeout stdout"
  assert_contains "$DERR" 'timed out twice (1s each)' "$engine double timeout warning"
}

TERM_IGNORE_HQ="$TMP/hq-term-ignore"
cat > "$TERM_IGNORE_HQ" <<'SH'
#!/usr/bin/perl
$SIG{TERM} = 'IGNORE';
open my $log, '>>', $ENV{TEST_STUB_LOG} or die $!;
print {$log} "runners monitor-check --session senior-1 --engine claude --json\n";
close $log;
open my $calls_file, '<', $ENV{TEST_STUB_LOG} or die $!;
my @calls = <$calls_file>;
close $calls_file;
if (@calls == 1) {
  # Outlives the 1s deadline + 0.5s grace, and the perl_wnohang mutation's
  # 2500ms red threshold, so that mutation cannot finish early.
  sleep 3;
  exit 0;
}
print qq({"ok":true,"action":"monitor-check","session_id":"senior-1","engine":"claude","active_lane_ids":[],"covered_lane_ids":[],"uncovered_lane_ids":[]}\n);
exit 0;
SH
chmod +x "$TERM_IGNORE_HQ"
TERM_IGNORE_BIN="$TMP/perl-term-ignore-bin"
mkdir -p "$TERM_IGNORE_BIN"
for program in awk bash cat date env grep head jq mktemp perl rm sleep tr; do
  real="$(command -v "$program" 2>/dev/null || true)"
  [ -n "$real" ] && ln -s "$real" "$TERM_IGNORE_BIN/$program"
done
ln -s "$TERM_IGNORE_HQ" "$TERM_IGNORE_BIN/hq"

WATCHDOG_TERM_IGNORE_HQ="$TMP/hq-watchdog-term-ignore"
cat > "$WATCHDOG_TERM_IGNORE_HQ" <<'SH'
#!/usr/bin/env bash
trap '' TERM
printf '%s\n' "$*" >> "$TEST_STUB_LOG"
# Outlives the 1s deadline + 1s grace per attempt. Two unkilled attempts take
# 7s, past the watchdog_kill mutation's 6500ms red threshold.
exec sleep 3.5
SH
chmod +x "$WATCHDOG_TERM_IGNORE_HQ"
WATCHDOG_TERM_IGNORE_BIN="$TMP/watchdog-term-ignore-bin"
mkdir -p "$WATCHDOG_TERM_IGNORE_BIN"
for program in awk bash cat date env grep head jq mktemp rm sleep tr; do
  real="$(command -v "$program" 2>/dev/null || true)"
  [ -n "$real" ] && ln -s "$real" "$WATCHDOG_TERM_IGNORE_BIN/$program"
done
ln -s "$WATCHDOG_TERM_IGNORE_HQ" "$WATCHDOG_TERM_IGNORE_BIN/hq"

perl_term_ignore() {
  echo "[3aa] Perl TERM-ignore child is killed after the grace period"
  reset_stub term-ignore
  TIME_START="$(test_now_ms)"
  run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$TERM_IGNORE_BIN" claude
  TIME_END="$(test_now_ms)"
  TIME_ELAPSED=$((TIME_END - TIME_START))
  [ "$DRC" = "0" ] && pass "TERM-ignore retry passes" || fail "TERM-ignore rc=$DRC stderr=$DERR"
  assert_empty "$DERR" "TERM-ignore first call retry warning"
  [ "$(stub_call_count)" = "2" ] && pass "TERM-ignore first call is retried once" || fail "TERM-ignore call count=$(stub_call_count)"
  [ "$TIME_ELAPSED" -lt 2500 ] && pass "TERM-ignore child is killed within deadline + grace + 1s (${TIME_ELAPSED}ms)"   || fail "TERM-ignore child exceeded deadline + grace + 1s (${TIME_ELAPSED}ms)"
}

posix_term_ignore() {
  echo "[3aa2] POSIX watchdog KILLs a TERM-ignoring child, retries, then fails open"
  reset_stub term-ignore
  TIME_START="$(test_now_ms)"
  run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$WATCHDOG_TERM_IGNORE_BIN" claude
  TIME_END="$(test_now_ms)"
  TIME_ELAPSED=$((TIME_END - TIME_START))
  [ "$DRC" = "0" ] && pass "POSIX TERM-ignore double timeout fails open" || fail "POSIX TERM-ignore rc=$DRC stderr=$DERR"
  assert_contains "$DERR" 'timed out twice (1s each)' "POSIX TERM-ignore double timeout warning"
  [ "$(stub_call_count)" = "2" ] && pass "POSIX TERM-ignore timeout retries exactly once" || fail "POSIX TERM-ignore call count=$(stub_call_count)"
  [ "$TIME_ELAPSED" -lt 6500 ] && pass "POSIX TERM-ignore child is killed within deadline + grace + scheduler margin (${TIME_ELAPSED}ms)" \
    || fail "POSIX TERM-ignore child exceeded deadline + grace + 1s per attempt (${TIME_ELAPSED}ms)"

  reset_stub blocked
  run_direct "$TIMEOUT_TEST" "$PAYLOAD_PASS" "$PATH_WITH_HQ" claude
  assert_contains "$DOUT" '"decision":"block"' "exit 2 still blocks"
  [ "$(stub_call_count)" = "1" ] && pass "exit 2 does not retry" || fail "exit-2 call count=$(stub_call_count)"
}

mutation_watchdog_kill() {
  echo "[3ab] required timeout mutations are detected"
  local mut="$TMP/mutation-watchdog-kill.sh"
  cp "$TIMEOUT_TEST" "$mut"
  sed -i 's/kill -KILL "\$child"/:/' "$mut"
  reset_stub term-ignore
  TIME_START="$(test_now_ms)"
  run_direct "$mut" "$PAYLOAD_PASS" "$WATCHDOG_TERM_IGNORE_BIN" claude
  TIME_END="$(test_now_ms)"
  TIME_ELAPSED=$((TIME_END - TIME_START))
  if [ "$TIME_ELAPSED" -ge 6500 ] && [ "$DRC" = "0" ] \
    && contains "$DERR" 'timed out twice (1s each)' && [ "$(stub_call_count)" = "2" ]; then
    echo "MUTATION_RED: watchdog_kill / TERM-ignore child exceeded deadline + grace + 1s per attempt ($TIME_ELAPSED ms)"
    pass "watchdog_kill escalation mutation"
  else
    fail "mutation watchdog_kill did not turn the timeout bound red ($TIME_ELAPSED ms)"
  fi
}

mutation_perl_marker_and_exit_124() {
  local mut="$TMP/mutation-perl-marker.sh"
  cp "$TIMEOUT_TEST" "$mut"
  sed -i '/if (open my \$marker_file/,/^[[:space:]]*}/d' "$mut"
  reset_stub double-hang
  run_direct "$mut" "$PAYLOAD_PASS" "$PATH_WITH_PERL" claude
  if [ "$(stub_call_count)" = "1" ] && contains "$DERR" 'exited 124'; then
    echo "MUTATION_RED: perl_deadline_marker / deadline marker write removed"
    pass "perl_deadline_marker"
  else
    fail "mutation perl_deadline_marker did not turn the suite red (calls=$(stub_call_count) stderr=$DERR)"
  fi

  mut="$TMP/mutation-perl-infers-124.sh"
  cp "$TIMEOUT_TEST" "$mut"
  sed -i '/# PERL_CALL_RETURN/a\    case "$?" in 124) : > "$marker" 2>/dev/null || true ;; esac' "$mut"
  reset_stub exit-124
  run_direct "$mut" "$PAYLOAD_PASS" "$PATH_WITH_PERL" claude
  if [ "$(stub_call_count)" = "2" ] || contains "$DERR" 'timed out twice'; then
    echo "MUTATION_RED: perl_exit_124_marker / child exit 124 must not write timeout marker"
    pass "perl_exit_124_marker"
  else
    fail "mutation perl_exit_124_marker did not turn the suite red"
  fi
}

mutation_perl_wnohang() {
  local mut="$TMP/mutation-perl-wnohang.sh"
  cp "$TIMEOUT_TEST" "$mut"
  sed -i 's/POSIX::WNOHANG()/0/' "$mut"
  reset_stub term-ignore
  TIME_START="$(test_now_ms)"
  run_direct "$mut" "$PAYLOAD_PASS" "$TERM_IGNORE_BIN" claude
  TIME_END="$(test_now_ms)"
  TIME_ELAPSED=$((TIME_END - TIME_START))
  if [ "$TIME_ELAPSED" -ge 2500 ]; then
    echo "MUTATION_RED: perl_wnohang / blocking wait exceeded the timeout bound ($TIME_ELAPSED ms)"
    pass "perl_wnohang"
  else
    fail "mutation perl_wnohang did not violate the timeout bound ($TIME_ELAPSED ms)"
  fi
}

mutation_inner_timeout() {
  local mut="$TMP/mutation-double-timeout.sh"
  cp "$TIMEOUT_TEST" "$mut"
  sed -i '/# INNER_TIMEOUT_MUST_NOT_BLOCK_RETURN/{n;s/exit 0/gate_error "$detail"; exit "$rc"/;}' "$mut"
  reset_stub double-hang
  run_direct "$mut" "$PAYLOAD_PASS" "$PATH_WITH_HQ" claude
  if contains "$DOUT" '"decision":"block"'; then
    echo "MUTATION_RED: inner_timeout / double-timeout fail-open return"
    pass "inner_timeout_guard"
  else
    fail "mutation inner_timeout did not turn the double timeout into a block"
  fi
}

echo "[3] every exit path is classified on Perl and POSIX-watchdog paths"
start_group perl-exits timeout_exit_classification perl
start_group perl-deadlines timeout_deadlines perl
start_group watchdog-exits timeout_exit_classification watchdog
start_group watchdog-deadlines timeout_deadlines watchdog
start_group codex-double-hang timeout_engine_double_hang codex
start_group grok-double-hang timeout_engine_double_hang grok
start_group perl-term-ignore perl_term_ignore
start_group posix-term-ignore posix_term_ignore
start_group mutation-watchdog-kill mutation_watchdog_kill
start_group mutation-perl-marker mutation_perl_marker_and_exit_124
start_group mutation-perl-wnohang mutation_perl_wnohang
start_group mutation-inner-timeout mutation_inner_timeout
join_groups

REM_MUT="$TMP/mutation-reminder.sh"
cp "$REMINDER_SRC" "$REM_MUT"
sed -i 's/--reminder/--help/' "$REM_MUT"
reset_stub active-a
rm -rf "$TMP/cache"
RRC=0
ROUT="$(printf '%s' "$REMINDER_PAYLOAD_SS" | env HQ_ROOT="$FIX" CLAUDE_PROJECT_DIR="$FIX" XDG_CACHE_HOME="$TMP/cache" PATH="$PATH_WITH_HQ" bash "$REM_MUT" SessionStart 2>"$TMP/reminder-mut-err")" || RRC=$?
if contains "$ROUT" 'CLI-REMINDER'; then fail "mutation reminder_command did not go red"; else echo "MUTATION_RED: reminder_command / --reminder forwarding"; pass "reminder_command"; fi

if [ "$FAIL" -eq 0 ]; then
  echo "ALL PASS: lanes-senior-monitor-stop-gate"
  exit 0
fi
echo "lanes-senior-monitor-stop-gate: $FAIL failure(s)" >&2
exit 1
