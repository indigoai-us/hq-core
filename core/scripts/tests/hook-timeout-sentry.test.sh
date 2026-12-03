#!/usr/bin/env bash
# Behavioral coverage for the timeout-warning watchdog. All Sentry collaborators
# are fake: the contract is the exact stdin JSON sent to `hq core sentry report`.
set -euo pipefail

ROOT="$(git rev-parse --show-toplevel)"
PORTABLE_LIB="$ROOT/core/scripts/lib/portable.sh"
GATE_SRC="$ROOT/.claude/hooks/hook-gate.sh"
MASTER_SRC="$ROOT/core/scripts/tests/fixtures/us027-retired/.claude/hooks/master-hook.sh"
WATCHDOG_SRC="$ROOT/.claude/hooks/hook-timeout-watchdog.sh"
PROBE_SRC="$ROOT/.claude/hooks/hook-timeout-probe.sh"
SETTINGS_SRC="$ROOT/.claude/settings.json"
REGISTRY_SRC="$ROOT/.claude/hooks/hook-registry.json"
CODEX_CONFIG_SRC="$ROOT/.codex/config.toml"
GROK_BRIDGE_SRC="$ROOT/core/scripts/tests/fixtures/us027-retired/.grok/hooks/hq-grok-user-bridge.json"
SYSTEM_JQ="$(command -v jq)"
SYSTEM_MV="$(command -v mv)"
export HQ_TEST_SYSTEM_MV="$SYSTEM_MV"
SYSTEM_NODE="$(command -v node 2>/dev/null || true)"
SYSTEM_QMD="$(command -v qmd 2>/dev/null || true)"

# shellcheck source=core/scripts/lib/portable.sh
. "$PORTABLE_LIB"

# master-hook.sh keeps the watchdog off by default in Git Bash because it is
# costly on Windows. This suite exercises watchdog behavior deliberately; the
# explicit disabled-path fixtures below still override this with 0.
export HQ_HOOK_TIMEOUT_SENTRY=1
export HQ_TEST_SYSTEM_JQ="$SYSTEM_JQ"
export HQ_TEST_SYSTEM_NODE="$SYSTEM_NODE"
export HQ_TEST_SYSTEM_QMD="$SYSTEM_QMD"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "  ok: $*"; }

has_recoverable_breadcrumb() {
  local breadcrumb_dir="$1" record claim
  for record in "$breadcrumb_dir"/*.json; do
    [ -f "$record" ] && return 0
  done
  # Same owner check the master uses for stale-claim recovery (PID plus start
  # time), so a reused PID cannot make a dead owner's claim look live.
  for claim in "$breadcrumb_dir"/*.json.consuming.*; do
    [ -f "$claim" ] || continue
    hook_timeout_owner_alive "${claim##*.consuming.}" || return 0
  done
  return 1
}

# Main Windows run 36805735147 completed case [18] in 11.608s (03:09:00.211Z–03:09:11.818Z).
# A 15s cap left only 3.392s after that passing run; the 30s Windows bound gives
# room for Git Bash process-start variance without changing the hook's behavior.
fixture_master_timeout_seconds() {
  case "${C179_TEST_SHELL_FAMILY:-$(uname -s 2>/dev/null || printf unknown)}" in
    MINGW*|MSYS*|CYGWIN*) printf '30' ;;
    *) printf '15' ;;
  esac
}

echo "[fixture-budget] simulated Windows receives headroom for nested dispatch startup"
[ "$(C179_TEST_SHELL_FAMILY=MSYS_NT fixture_master_timeout_seconds)" = "30" ] \
  || fail "simulated Git Bash fixture budget must be 30 seconds"
[ "$(C179_TEST_SHELL_FAMILY=Linux fixture_master_timeout_seconds)" = "15" ] \
  || fail "Linux fixture budget must stay 15 seconds"

TMP="$(mktemp -d)"
export HQ_TEST_HQ_UPDATE_CHECK="$TMP/hq-update-check"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/bin"
timeout_version=""
timeout_bin="$(command -v timeout 2>/dev/null || true)"
if command -v timeout >/dev/null 2>&1; then
  timeout_version="$("$timeout_bin" --version 2>/dev/null || true)"
fi
case "$timeout_version" in
  *"GNU coreutils"*) ;;
  *)
    # Git Bash may have GNU timeout.exe installed even when Windows' native
    # timeout.exe shadows it earlier on PATH.
    for candidate in /usr/bin/timeout.exe /usr/bin/timeout /bin/timeout.exe /bin/timeout; do
      [ -x "$candidate" ] || continue
      candidate_version="$("$candidate" --version 2>/dev/null || true)"
      case "$candidate_version" in
        *"GNU coreutils"*) timeout_bin="$candidate"; timeout_version="$candidate_version"; break ;;
      esac
    done
    ;;
esac
case "$timeout_version" in
  *"GNU coreutils"*)
    # Always put the shim in $TMP/bin, even when GNU timeout is already first
    # on PATH. Some sections run hooks with a narrowed
    # PATH="<root>/bin:$TMP/bin:/usr/bin:/bin"; when timeout lives elsewhere
    # (Homebrew's /opt/homebrew/bin on macOS) it would not be found there and
    # the bounded run would exit 127 before the hook ran.
    export HQ_TEST_GNU_TIMEOUT_BIN="$timeout_bin"
    cat > "$TMP/bin/timeout" <<'EOF'
#!/usr/bin/env bash
exec "${HQ_TEST_GNU_TIMEOUT_BIN:?}" "$@"
EOF
    chmod +x "$TMP/bin/timeout"
    PATH="$TMP/bin:$PATH"
    export PATH
    ;;
  *)
    command -v perl >/dev/null 2>&1 || fail 'neither GNU timeout nor Perl is available for bounded hook tests'
    cat > "$TMP/bin/timeout" <<'EOF'
#!/usr/bin/env bash
# Real timeout accepts -k DURATION (master-hook.sh passes it for safety
# guards). Accept and drop it; this alarm-only fallback sends no follow-up KILL.
while [ "$#" -gt 0 ]; do
  case "$1" in
    -k) shift 2 ;;
    --kill-after=*|--foreground|--preserve-status) shift ;;
    *) break ;;
  esac
done
seconds="${1%s}"
shift
exec perl -e 'alarm shift; exec @ARGV or exit 127' "$seconds" "$@"
EOF
    chmod +x "$TMP/bin/timeout"
    PATH="$TMP/bin:$PATH"
    export PATH
    ;;
esac
# Sections that narrow PATH to "<root>/bin:$TMP/bin:/usr/bin:/bin" rely on this
# shim; without it they exit 127 wherever timeout is not in /usr/bin or /bin.
[ -x "$TMP/bin/timeout" ] || fail "no bounded timeout shim in \$TMP/bin"

make_root() {
  local name="$1"
  local root="$TMP/$name"
  mkdir -p "$root/.claude/hooks" "$root/.codex" "$root/.grok/hooks" "$root/core/scripts/lib" "$root/workspace" "$root/bin"
  cp "$SETTINGS_SRC" "$root/.claude/settings.json"
  [ ! -f "$REGISTRY_SRC" ] || cp "$REGISTRY_SRC" "$root/.claude/hooks/hook-registry.json"
  # The registry's fail_closed PreToolUse guards must ship with it: master-hook
  # blocks every matching call when such a guard script is missing.
  local guard="block-credential-file-read.sh"
  [ ! -f "$ROOT/.claude/hooks/$guard" ] || cp "$ROOT/.claude/hooks/$guard" "$root/.claude/hooks/$guard"
  # A missing PreToolUse safety guard blocks too, so each ships as an allow
  # stub. make_gate_hook later replaces the detect-secrets stub.
  local safety_script
  if [ -f "$root/.claude/hooks/hook-registry.json" ]; then
    for safety_script in $(jq -r '.hooks.PreToolUse[]?.hooks[]? | select(.safety == true) | .script' \
        "$root/.claude/hooks/hook-registry.json" | sort -u); do
      [ ! -e "$root/$safety_script" ] || continue
      mkdir -p "$(dirname "$root/$safety_script")"
      printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' > "$root/$safety_script"
      chmod +x "$root/$safety_script"
    done
  fi
  cp "$ROOT/.claude/hooks/bash-arith-subst-guard-lib.sh" "$ROOT/.claude/hooks/path-fold-lib.sh" "$root/.claude/hooks/"
  cp "$CODEX_CONFIG_SRC" "$root/.codex/config.toml"
  cp "$GROK_BRIDGE_SRC" "$root/.grok/hooks/hq-grok-user-bridge.json"
  cp "$GATE_SRC" "$root/.claude/hooks/hook-gate.sh"
  cp "$MASTER_SRC" "$root/.claude/hooks/master-hook.sh"
  cp "$ROOT/core/scripts/lib/hook-adapter-core.sh" "$root/core/scripts/lib/hook-adapter-core.sh"
  [ ! -f "$PROBE_SRC" ] || cp "$PROBE_SRC" "$root/.claude/hooks/hook-timeout-probe.sh"
  # The production watchdog is copied when it exists. Leaving it absent is the
  # intended RED state for this test file against the unmodified scripts.
  [ ! -f "$WATCHDOG_SRC" ] || cp "$WATCHDOG_SRC" "$root/.claude/hooks/hook-timeout-watchdog.sh"
  printf 'hqVersion: "15.0.131"\n' > "$root/core/core.yaml"
  : > "$root/core/scripts/hook-lib.sh"
  chmod +x "$root/.claude/hooks/hook-gate.sh" "$root/.claude/hooks/master-hook.sh"
  [ ! -e "$root/.claude/hooks/hook-timeout-watchdog.sh" ] || chmod +x "$root/.claude/hooks/hook-timeout-watchdog.sh"
  cat > "$root/bin/hq" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "--version" ]; then
  printf '%s\n' "${HQ_TEST_HQ_VERSION:-5.183.0}"
  exit 0
fi
printf '%s\n' "${HQ_NO_UPDATE_CHECK:-unset}" >> "${HQ_TEST_HQ_UPDATE_CHECK:?}"
printf '%s\n' "$*" >> "${HQ_TEST_HQ_ARGS:?}"
cat >> "${HQ_TEST_HQ_STDIN:?}"
printf '\n---EVENT---\n' >> "${HQ_TEST_HQ_STDIN:?}"
printf 'reported\n' >> "${HQ_TEST_HQ_ACK:?}"
if [ "${HQ_TEST_HQ_FAIL:-0}" = "1" ]; then
  exit 17
fi
EOF
  chmod +x "$root/bin/hq"
  # Keep hq_augment_path on its fast path so fixture hq remains the reporter.
  # Delegate any actual node/qmd call to the host tool rather than changing its
  # behavior; fail clearly if the host does not provide that optional tool.
  cat > "$root/bin/node" <<'EOF'
#!/usr/bin/env bash
if [ -n "${HQ_TEST_SYSTEM_NODE:-}" ]; then
  exec "$HQ_TEST_SYSTEM_NODE" "$@"
fi
printf 'node unavailable in isolated hook fixture\n' >&2
exit 127
EOF
  cat > "$root/bin/qmd" <<'EOF'
#!/usr/bin/env bash
if [ -n "${HQ_TEST_SYSTEM_QMD:-}" ]; then
  exec "$HQ_TEST_SYSTEM_QMD" "$@"
fi
printf 'qmd unavailable in isolated hook fixture\n' >&2
exit 127
EOF
  chmod +x "$root/bin/node" "$root/bin/qmd"
  : > "$root/hq.ack"
  printf '%s' "$root"
}

set_timeout() {
  local root="$1" needle="$2" timeout="$3"
  # Gated hooks declare their timeout in hook-registry.json; patch the id there
  # too so a directly-invoked gate resolves the same value.
  if [ -f "$root/.claude/hooks/hook-registry.json" ]; then
    local reg_id="${needle#*hook-gate.sh\" }"; reg_id="${reg_id%% *}"
    jq --arg id "$reg_id" --argjson timeout "$timeout" '
      .hooks |= with_entries(.value |= map(.hooks |= map(if .id == $id then .timeout = $timeout else . end)))
    ' "$root/.claude/hooks/hook-registry.json" > "$root/.claude/hooks/hook-registry.json.next"
    mv "$root/.claude/hooks/hook-registry.json.next" "$root/.claude/hooks/hook-registry.json"
  fi
  jq --arg needle "$needle" --argjson timeout "$timeout" '
    .hooks |= with_entries(
      .value |= map(
        .hooks |= map(
          if .type == "command" and (.command | contains($needle))
          then .timeout = $timeout
          else .
          end
        )
      )
    )
  ' "$root/.claude/settings.json" > "$root/.claude/settings.json.next"
  mv "$root/.claude/settings.json.next" "$root/.claude/settings.json"
}

make_gate_hook() {
  local root="$1" body="$2"
  printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' "$body" > "$root/.claude/hooks/detect-secrets.sh"
  chmod +x "$root/.claude/hooks/detect-secrets.sh"
}

sha256_fields() {
  if command -v shasum >/dev/null 2>&1; then
    printf '%s\0' "$@" | shasum -a 256 | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    printf '%s\0' "$@" | sha256sum | awk '{print $1}'
  else
    printf '%s\0' "$@" | openssl dgst -sha256 | awk '{print $NF}'
  fi
}

wait_for_reports() {
  local root="$1" expected="$2"
  for _ in $(seq 1 750); do
    [ "$(wc -l < "$root/hq.ack")" -ge "$expected" ] && return 0
    sleep 0.02
  done
  fail "timed out waiting for $expected reporter invocation(s)"
}

payload() {
  local session="$1"
  jq -cn --arg session "$session" '{
    hook_event_name: "PreToolUse",
    tool_name: "Bash",
    session_id: $session,
    tool_input: {command: "SUPER_SECRET_COMMAND_VALUE"}
  }'
}

payload_for_event() {
  local event="$1" session="$2"
  jq -cn --arg event "$event" --arg session "$session" '{
    hook_event_name: $event,
    tool_name: "Bash",
    session_id: $session,
    tool_input: {command: "SUPER_SECRET_COMMAND_VALUE"}
  }'
}

payload_for_event_with_cwd() {
  local event="$1" session="$2" cwd="$3"
  jq -cn --arg event "$event" --arg session "$session" --arg cwd "$cwd" '{
    hook_event_name: $event,
    tool_name: "Bash",
    session_id: $session,
    cwd: $cwd,
    tool_input: {command: "SUPER_SECRET_COMMAND_VALUE"}
  }'
}

write_timeout_breadcrumb() {
  local root="$1" session="$2" hook_path="$3" hook_event="$4" threshold="$5"
  local session_hash breadcrumb_dir
  session_hash="$(sha256_fields "$session")"
  [ -n "$session_hash" ] || fail "could not derive SHA-256 session key for breadcrumb fixture"
  breadcrumb_dir="$root/workspace/.hook-timeout-breadcrumbs/$session_hash"
  mkdir -p "$breadcrumb_dir"
  jq -cn \
    --arg hook_path "$hook_path" \
    --arg hook_event "$hook_event" \
    --arg threshold "$threshold" \
    '{hook_path: $hook_path, hook_event: $hook_event, threshold: $threshold, elapsed_ms: 120000, declared_timeout_ms: 300000, written_at: (now | floor)}' \
    > "$breadcrumb_dir/${threshold}-fixture.json"
}

run_gate() {
  local root="$1" session="$2" out="$3" err="$4"
  shift 4
  env \
    PATH="$root/bin:$PATH" \
    BASH_ENV= \
    HQ_TEST_HQ_ARGS="$root/hq.args" \
    HQ_TEST_HQ_STDIN="$root/hq.stdin" \
    HQ_TEST_HQ_ACK="$root/hq.ack" \
    HQ_HOOK_TIMEOUT_SENTRY_LEAD_SECONDS=2 \
    HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$root/watchdog.trigger" \
    HQ_HOOK_TIMEOUT_SENTRY_TEST_ARMED_FILE="$root/watchdog.armed" \
    HQ_HOOK_TIMEOUT_SENTRY_TEST_STATUS_FILE="$root/watchdog.status" \
    "$@" \
    timeout 15s bash "$root/.claude/hooks/hook-gate.sh" detect-secrets "$root/.claude/hooks/detect-secrets.sh" \
      >"$out" 2>"$err" <<<"$(payload "$session")"
}

run_watchdog_for_fingerprint() {
  local root="$1" hook_path="$2" event="$3" label="$4" root_arg="${5:-$1}"
  local report="$root/$label.hq.stdin" acknowledgement="$root/$label.hq.ack"

  printf '%s\t%s\t%s\n' master-child "$hook_path" relative > "$root/watchdog.trigger"
  env \
    PATH="$root/bin:$PATH" \
    HQ_TEST_HQ_ARGS="$root/$label.hq.args" \
    HQ_TEST_HQ_STDIN="$report" \
    HQ_TEST_HQ_ACK="$acknowledgement" \
    HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
    HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$root/watchdog.trigger" \
    timeout 15s bash "$root/.claude/hooks/hook-timeout-watchdog.sh" \
      --root "$root_arg" --source master-child --hook-path "$hook_path" \
      --event "$event" --threshold relative --started-at 0 \
      >"$root/$label.out" 2>"$root/$label.err" <<<"$(payload_for_event "$event" "$label-session")"
  [ "$(grep -c '^---EVENT---$' "$report")" = "1" ] \
    || fail "$label watchdog did not report exactly one event"
  [ ! -s "$root/$label.err" ] || fail "$label watchdog wrote to stderr"
}

fingerprint_from_report() {
  jq -r '.fingerprint' < <(sed '/^---EVENT---$/,$d' "$1")
}

# Fixtures reach the watchdog's deterministic test seam, then wait for the
# fake reporter's observable acknowledgement. The timeout in run_gate is only
# a diagnostic escape hatch; no assertion depends on a duration elapsing.
# shellcheck disable=SC2016 # This fixture expands when the delegated hook runs.
gate_trigger_and_wait='printf "%s\t%s\t%s\n" hook-gate "$0" relative > "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"; while [ "$(wc -l < "${HQ_TEST_HQ_ACK:?}")" -lt 1 ]; do sleep 0.02; done'

event_count() {
  local root="$1"
  [ -f "$root/hq.stdin" ] || { printf '0'; return; }
  grep -c '^---EVENT---$' "$root/hq.stdin" || true
}

if ps -eww -o args= >/dev/null 2>&1; then
  WATCHDOG_PROCESS_PROBE_MODE="ps -eww -o args="
else
  # Git Bash's MSYS ps does not implement GNU `-o args=`.
  WATCHDOG_PROCESS_PROBE_MODE="ps -ef"
fi

watchdog_process_listing() {
  case "$WATCHDOG_PROCESS_PROBE_MODE" in
    'ps -eww -o args=')
      # shellcheck disable=SC2009 # -ww keeps the exact watcher path visible.
      ps -eww -o args=
      ;;
    'ps -ef')
      # shellcheck disable=SC2009 # MSYS fallback, verified by the positive control below.
      ps -ef
      ;;
  esac
}

watchdog_process_visible() {
  local marker="$1" listing
  listing="$(watchdog_process_listing)" || return 1
  case "$listing" in *"$marker"*) return 0 ;; esac
  return 1
}

watchdog_running() {
  local root="$1"
  watchdog_process_visible "$root/.claude/hooks/hook-timeout-watchdog.sh"
}

assert_watchdog_process_probe() {
  local probe_root="$TMP/process-probe"
  local probe_script="$probe_root/.claude/hooks/hook-timeout-watchdog-probe.sh"
  local probe_pid
  mkdir -p "${probe_script%/*}"
  cat > "$probe_script" <<'EOF'
#!/usr/bin/env bash
while :; do sleep 0.1; done
EOF
  chmod +x "$probe_script"
  bash "$probe_script" &
  probe_pid=$!

  for _ in $(seq 1 100); do
    if watchdog_process_visible "$probe_script"; then
      kill "$probe_pid" >/dev/null 2>&1 || true
      wait "$probe_pid" 2>/dev/null || true
      pass "process probe sees a live watchdog-shaped bash command ($WATCHDOG_PROCESS_PROBE_MODE)"
      return 0
    fi
    sleep 0.02
  done

  kill "$probe_pid" >/dev/null 2>&1 || true
  wait "$probe_pid" 2>/dev/null || true
  fail "watchdog process probe is blind on this platform: $WATCHDOG_PROCESS_PROBE_MODE could not see live $probe_script"
}

echo "[probe] process table can observe a live watchdog-shaped command"
assert_watchdog_process_probe

if [ "${HQ_HOOK_TIMEOUT_SENTRY_SKIP_PLATFORM_PROBE_TEST:-0}" != "1" ]; then
echo "[probe] load and Windows spawn probes cover all supported platforms"
probe_failures=0
probe_assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$actual" = "$expected" ]; then
    pass "$label"
  else
    probe_failures=$((probe_failures + 1))
    printf 'FAIL: %s expected <%s>, got <%s>\n' "$label" "$expected" "$actual" >&2
  fi
}
make_fixture_gnu_timeout() {
  local bin_dir="$1"
  cat > "$bin_dir/timeout" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
  printf 'timeout (GNU coreutils) 9.1\n'
  exit 0
fi
while [ "${1:-}" = "-k" ] || [ "${1:-}" = "-s" ]; do shift 2; done
[ "$#" -ge 2 ] || exit 2
shift
exec "$@"
EOF
  chmod +x "$bin_dir/timeout"
}
if [ -f "$PROBE_SRC" ]; then
  . "$PROBE_SRC"
  probe_root="$TMP/platform-probe"
  mkdir -p "$probe_root/bin"
  make_fixture_gnu_timeout "$probe_root/bin"
  printf '1.25 0.75 3.50 1/20 100\n' > "$probe_root/linux-loadavg"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "{ 2.75 1.50 0.40 }\\n"' \
    > "$probe_root/bin/sysctl"
  chmod +x "$probe_root/bin/sysctl"
  probe_assert_eq 'Linux load average reads /proc/loadavg' '1.25' \
    "$(hook_timeout_load_average Linux "$probe_root/linux-loadavg" "$probe_root/bin/sysctl")"
  probe_assert_eq 'Darwin load average parses sysctl braces' '2.75' \
    "$(hook_timeout_load_average Darwin "$probe_root/missing-loadavg" "$probe_root/bin/sysctl")"
probe_assert_eq 'Windows has a distinct unsupported-platform load value' 'unsupported_platform' \
  "$(hook_timeout_load_average MINGW64_NT-10.0 "$probe_root/missing-loadavg" "$probe_root/bin/sysctl")"
probe_assert_eq 'failed Linux load probe remains unavailable' 'unavailable' \
  "$(hook_timeout_load_average Linux "$probe_root/missing-loadavg" "$probe_root/bin/sysctl")"
  probe_assert_eq 'Linux platform name is bounded' 'linux' \
    "$(hook_timeout_os_name Linux)"
  probe_assert_eq 'Darwin platform name is bounded' 'macos' \
    "$(hook_timeout_os_name Darwin)"
  probe_assert_eq 'Git Bash platform name is bounded' 'windows' \
    "$(hook_timeout_os_name MINGW64_NT-10.0)"
  if hook_timeout_has_gnu_timeout; then
    printf '%s\n' '#!/usr/bin/env bash' 'trap "" TERM' 'exec sleep 4' \
      > "$probe_root/bin/term-resistant"
    chmod +x "$probe_root/bin/term-resistant"
    bounded_probe_rc=0
    hook_timeout_run_bounded 1 "$probe_root/bin/term-resistant" 2>/dev/null || bounded_probe_rc=$?
    probe_assert_eq 'GNU bounded probe kills a TERM-resistant command' 137 "$bounded_probe_rc"
  fi
  printf '%s\n' '#!/bin/sh' \
    'printf x >> "${HQ_TEST_SPAWN_CALLS:?}"' \
    > "$probe_root/bin/fake-bash"
  chmod +x "$probe_root/bin/fake-bash"
  export HQ_TEST_SPAWN_CALLS="$probe_root/spawn-calls"
  export HQ_TEST_POWERSHELL_CALLS="$probe_root/powershell-calls"
  : > "$HQ_TEST_POWERSHELL_CALLS"
  cat > "$probe_root/bin/powershell-fixture" <<'EOF'
#!/usr/bin/env bash
[ -n "${HQ_HOOK_TIMEOUT_SPAWN_SHELL:-}" ] || exit 127
printf x >> "${HQ_TEST_POWERSHELL_CALLS:?}"
printf '17'
EOF
  chmod +x "$probe_root/bin/powershell-fixture"
  spawn_cache="$probe_root/session.spawn-ms"
  spawn_first="$(PATH="$probe_root/bin:$PATH" hook_timeout_spawn_ms "$spawn_cache" "$probe_root/bin/fake-bash" MINGW64_NT-10.0 "$probe_root/bin/powershell-fixture")"
  spawn_second="$(PATH="$probe_root/bin:$PATH" hook_timeout_spawn_ms "$spawn_cache" "$probe_root/bin/fake-bash" MINGW64_NT-10.0 "$probe_root/bin/powershell-fixture")"
  case "$spawn_first" in ''|*[!0-9]*) probe_failures=$((probe_failures + 1)); echo 'FAIL: Windows spawn probe did not return milliseconds' >&2 ;; esac
  probe_assert_eq 'Windows spawn probe cache is stable' "$spawn_first" "$spawn_second"
  probe_assert_eq 'Windows spawn probe does not start PowerShell' 0 "$(wc -c < "$HQ_TEST_POWERSHELL_CALLS" | tr -d ' ')"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\\n" bash.exe node.exe node.exe git.exe' > "$probe_root/bin/fake-ps"
  chmod +x "$probe_root/bin/fake-ps"
  probe_assert_eq 'Windows process probe counts only bash and node' 3 \
    "$(PATH="$probe_root/bin:$PATH" hook_timeout_windows_process_count "$probe_root/bin/fake-ps")"
  windows_probe="$(PATH="$probe_root/bin:$PATH" hook_timeout_windows_probe_json "$probe_root/bin/fake-bash" "$probe_root/bin/fake-ps")"
  jq -e '.spawn_ms | type == "number" and . >= 0 and . <= 2000' <<<"$windows_probe" >/dev/null \
    || { probe_failures=$((probe_failures + 1)); echo 'FAIL: Windows probe fixture omitted bounded bash spawn time' >&2; }
  jq -e '.process_count == 3' <<<"$windows_probe" >/dev/null \
    || { probe_failures=$((probe_failures + 1)); echo 'FAIL: Windows probe fixture omitted bash/node count' >&2; }
  probe_assert_eq 'Windows context probe still avoids PowerShell' 0 "$(wc -c < "$HQ_TEST_POWERSHELL_CALLS" | tr -d ' ')"
  interrupted_spawn_cache="$probe_root/session.spawn-interrupted-ms"
  interrupted_spawn_started="$probe_root/interrupted-spawn-started"
  interrupted_spawn_release="$probe_root/interrupted-spawn-release"
  export HQ_TEST_INTERRUPTED_SPAWN_STARTED="$interrupted_spawn_started"
  export HQ_TEST_INTERRUPTED_SPAWN_RELEASE="$interrupted_spawn_release"
  (
    hook_timeout_run_bounded() {
      : > "$HQ_TEST_INTERRUPTED_SPAWN_STARTED"
      while [ ! -e "$HQ_TEST_INTERRUPTED_SPAWN_RELEASE" ]; do sleep 0.01; done
      return 0
    }
    hook_timeout_spawn_ms "$interrupted_spawn_cache" "$probe_root/bin/fake-bash" Linux
  ) > "$probe_root/interrupted-spawn.out" 2>/dev/null &
  interrupted_spawn_pid=$!
  for _ in {1..200}; do
    [ -e "$interrupted_spawn_started" ] && break
    sleep 0.01
  done
  if [ ! -e "$interrupted_spawn_started" ]; then
    probe_failures=$((probe_failures + 1))
    echo 'FAIL: interrupted spawn probe did not reach the bounded child call' >&2
  fi
  kill -TERM "$interrupted_spawn_pid" 2>/dev/null || true
  if wait "$interrupted_spawn_pid"; then interrupted_spawn_rc=0; else interrupted_spawn_rc=$?; fi
  : > "$interrupted_spawn_release"
  sleep 0.02
  [ ! -e "$interrupted_spawn_cache.lock" ] \
    || { probe_failures=$((probe_failures + 1)); echo 'FAIL: interrupted spawn probe left its cache lock behind' >&2; }
  export HQ_TEST_SPAWN_CALLS="$probe_root/interrupted-spawn-retry-calls"
  interrupted_spawn_retry="$(hook_timeout_spawn_ms "$interrupted_spawn_cache" "$probe_root/bin/fake-bash" Linux)"
  case "$interrupted_spawn_retry" in ''|*[!0-9]*) probe_failures=$((probe_failures + 1)); echo 'FAIL: spawn probe could not retry after interruption' >&2 ;; esac
  probe_assert_eq 'interrupted spawn probe can be retried' x "$(<"$HQ_TEST_SPAWN_CALLS")"
  [ "$interrupted_spawn_rc" -ne 0 ] \
    || { probe_failures=$((probe_failures + 1)); echo 'FAIL: interrupted spawn probe unexpectedly completed' >&2; }
  if [ "$(hook_timeout_os_name "$(uname -s 2>/dev/null || true)")" = windows ]; then
    real_bash="$(command -v bash 2>/dev/null || true)"
    real_spawn_cache="$probe_root/session.spawn-windows-real-ms"
    real_spawn="$(hook_timeout_spawn_ms "$real_spawn_cache" "$real_bash" MINGW64_NT-10.0)"
    case "$real_spawn" in ''|*[!0-9]*) probe_failures=$((probe_failures + 1)); echo 'FAIL: bounded Git Bash spawn probe did not return milliseconds' >&2 ;; esac
    real_spawn_cached="$(hook_timeout_spawn_ms "$real_spawn_cache" "$real_bash" MINGW64_NT-10.0)"
    probe_assert_eq 'Git Bash spawn result is cached without PowerShell' "$real_spawn" "$real_spawn_cached"
  fi
  if [ "$(hook_timeout_os_name "$(uname -s 2>/dev/null || true)")" != windows ] && command -v perl >/dev/null 2>&1; then
    fallback_bin="$probe_root/no-timeout-bin"
    mkdir -p "$fallback_bin"
    for fallback_tool in perl date rm mv; do
      fallback_path="$(command -v "$fallback_tool" 2>/dev/null || true)"
      if [ -n "$fallback_path" ]; then
        ln -s "$fallback_path" "$fallback_bin/$fallback_tool"
      else
        probe_failures=$((probe_failures + 1))
        printf 'FAIL: Perl timeout fallback requires %s\n' "$fallback_tool" >&2
      fi
    done
cat > "$fallback_bin/timeout" <<'EOF'
#!/bin/sh
printf 'Windows timeout usage help\n'
exit 1
EOF
    chmod +x "$fallback_bin/timeout"
    if PATH="$fallback_bin" hook_timeout_has_gnu_timeout; then
      probe_failures=$((probe_failures + 1))
      echo 'FAIL: non-GNU timeout was treated as GNU coreutils' >&2
    fi
    export HQ_TEST_SPAWN_CALLS="$probe_root/spawn-fallback-calls"
    fallback_cache="$probe_root/session.spawn-fallback-ms"
    spawn_fallback="$(PATH="$fallback_bin" hook_timeout_spawn_ms "$fallback_cache" "$probe_root/bin/fake-bash")"
    spawn_fallback_cached="$(PATH="$fallback_bin" hook_timeout_spawn_ms "$fallback_cache" "$probe_root/bin/fake-bash")"
    case "$spawn_fallback" in ''|*[!0-9]*) probe_failures=$((probe_failures + 1)); echo 'FAIL: Perl spawn fallback did not return milliseconds' >&2 ;; esac
    probe_assert_eq 'Perl spawn fallback cache is stable without GNU timeout' "$spawn_fallback" "$spawn_fallback_cached"
    probe_assert_eq 'Perl fallback measures the child shell once per session' 1 "$(wc -c < "$HQ_TEST_SPAWN_CALLS" | tr -d ' ')"
  fi
  unset HQ_TEST_SPAWN_CALLS
else
  probe_failures=$((probe_failures + 9))
  echo 'FAIL: Linux, Darwin, and Windows probe helpers are absent on the base revision' >&2
fi
[ "$probe_failures" -eq 0 ] || fail "platform probe regressions: $probe_failures assertion(s) failed"
load_watchdog_function() {
  local name="$1" body
  body="$(sed -n "/^${name}() {/,/^}/p" "$WATCHDOG_SRC")"
  [ -n "$body" ] || fail "required watchdog diagnostic function is missing: $name"
  eval "$body"
}
load_watchdog_function normalize_cwd_path
load_watchdog_function classify_cwd_paths
load_watchdog_function cwd_kind
load_watchdog_function root_storage_class
load_watchdog_function cached_root_storage_class

root=""
cwd=""
probe_assert_eq 'empty root has its own cwd kind' root_unset "$(cwd_kind)"
root="$probe_root/root-file"
: > "$root"
cwd="$probe_root/inside"
probe_assert_eq 'non-directory root has its own cwd kind' root_not_directory "$(cwd_kind)"
root="$probe_root/hq-root"
mkdir -p "$root"
cwd=""
probe_assert_eq 'empty cwd has its own cwd kind' cwd_unset "$(cwd_kind)"
cwd="$probe_root/outside"
probe_assert_eq 'cwd outside root has its own cwd kind' cwd_outside_root "$(cwd_kind)"
cwd="$root"
probe_assert_eq 'HQ root remains a closed cwd kind' hq-root "$(cwd_kind)"
cwd="$root/repos/private/hq-cli"
probe_assert_eq 'repo remains a closed cwd kind' repo "$(cwd_kind)"
cwd="$root/workspace/worktrees/card"
probe_assert_eq 'worktree remains a closed cwd kind' worktree "$(cwd_kind)"
cwd="$root/companies/indigo"
probe_assert_eq 'other HQ subdirectories have their own cwd kind' hq_subdir "$(cwd_kind)"
probe_assert_eq 'Windows drive path normalizes for comparison' g:/hq \
  "$(normalize_cwd_path 'G:/HQ' MINGW64_NT-10.0)"
probe_assert_eq 'Windows drive repo paths classify across separators and case' repo \
  "$(classify_cwd_paths 'G:\HQ' 'g:/hq/repos/private/hq-cli' MINGW64_NT-10.0)"

storage_probe_bin="$probe_root/storage-probe-bin"
mkdir -p "$storage_probe_bin"
cat > "$storage_probe_bin/powershell-fixture" <<'EOF'
#!/usr/bin/env bash
[ -z "${HQ_TEST_ROOT_STORAGE_CALLS:-}" ] || printf 'called\n' >> "$HQ_TEST_ROOT_STORAGE_CALLS"
case "${HQ_TEST_ROOT_STORAGE_CLASS:-}" in
  system_drive|non_system_fixed_drive|network_or_mapped_drive) printf '%s\n' "$HQ_TEST_ROOT_STORAGE_CLASS" ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$storage_probe_bin/powershell-fixture"
  for storage_class in system_drive non_system_fixed_drive network_or_mapped_drive; do
    actual="$(HQ_TEST_ROOT_STORAGE_CLASS="$storage_class" root_storage_class 'G:/HQ' MINGW64_NT-10.0 "$storage_probe_bin/powershell-fixture")"
  probe_assert_eq "root storage reports $storage_class" "$storage_class" "$actual"
  [[ ! "$actual" =~ [A-Za-z]:|[/\\] ]] || fail "root storage value contains path syntax: $actual"
  done
probe_assert_eq 'drive-root paths retain their drive class' system_drive \
  "$(HQ_TEST_ROOT_STORAGE_CLASS=system_drive root_storage_class 'C:/' MINGW64_NT-10.0 "$storage_probe_bin/powershell-fixture")"
storage_cache="$probe_root/root-storage-cache/classification"
storage_calls="$probe_root/root-storage-cache/probe-count"
first_cached_storage="$(HQ_TEST_ROOT_STORAGE_CLASS=network_or_mapped_drive HQ_TEST_ROOT_STORAGE_CALLS="$storage_calls" \
  cached_root_storage_class 'G:/HQ' MINGW64_NT-10.0 "$storage_cache" "$storage_probe_bin/powershell-fixture")"
second_cached_storage="$(HQ_TEST_ROOT_STORAGE_CLASS=system_drive HQ_TEST_ROOT_STORAGE_CALLS="$storage_calls" \
  cached_root_storage_class 'G:/HQ' MINGW64_NT-10.0 "$storage_cache" "$storage_probe_bin/powershell-fixture")"
probe_assert_eq 'cached root storage preserves the resolved class' network_or_mapped_drive "$second_cached_storage"
probe_assert_eq 'root storage process probe runs once per cache key' 1 "$(wc -l < "$storage_calls" | tr -d ' ')"
[[ ! "$first_cached_storage" =~ [A-Za-z]:|[/\\] ]] || fail "cached root storage value contains path syntax: $first_cached_storage"
  probe_assert_eq 'failed root storage probe has an explicit negative value' unavailable \
    "$(HQ_TEST_ROOT_STORAGE_CLASS= root_storage_class 'relative/root' MINGW64_NT-10.0 "$storage_probe_bin/powershell-fixture")"

[ "$probe_failures" -eq 0 ] || fail "load, cwd, and storage diagnostics: $probe_failures assertion(s) failed"
pass 'load, cwd, and storage diagnostics return bounded fixture values'
fi

child_timeout_real_time_section() {
  echo "[17] child timeout emits one completion event with the timeout exit code"
  R17="$(make_root child-timeout)"
  case "$(uname -s 2>/dev/null || printf unknown)" in
    MINGW*|MSYS*|CYGWIN*) ;;
    *)
      # Exercise the macOS-style Perl alarm timeout shim even when GNU timeout
      # exists on the test host. Its SIGALRM status must map to the hook contract.
      cat > "$R17/bin/timeout" <<'EOF'
#!/usr/bin/env bash
# Real timeout accepts -k DURATION (master-hook.sh passes it for safety
# guards). Accept and drop it; this alarm-only fallback sends no follow-up KILL.
while [ "$#" -gt 0 ]; do
  case "$1" in
    -k) shift 2 ;;
    --kill-after=*|--foreground|--preserve-status) shift ;;
    *) break ;;
  esac
done
seconds="${1%s}"
shift
exec perl -e 'alarm shift; exec @ARGV or exit 127' "$seconds" "$@"
EOF
      chmod +x "$R17/bin/timeout"
      ;;
  esac
  mkdir -p "$R17/core/hooks/PreToolUse"
  printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'sleep 2' \
    > "$R17/core/hooks/PreToolUse/10-timeout-child.sh"
  chmod +x "$R17/core/hooks/PreToolUse/10-timeout-child.sh"
  set +e
  env \
    BASH_ENV= \
    PATH="$R17/bin:$PATH" \
    HQ_TEST_HQ_ARGS="$R17/hq.args" \
    HQ_TEST_HQ_STDIN="$R17/hq.stdin" \
    HQ_TEST_HQ_ACK="$R17/hq.ack" \
    HQ_HOOK_TIMEOUT_SENTRY=0 \
    HQ_MASTER_CHILD_TIMEOUT=1 \
    HQ_MASTER_BLOCKING_CHILD_TIMEOUT=1 \
    timeout 15s bash "$R17/.claude/hooks/master-hook.sh" PreToolUse \
    >"$R17/out" 2>"$R17/err" <<<"$(payload_for_event PreToolUse child-timeout-session)"
  child_timeout_rc=$?
  set -e
  [ "$child_timeout_rc" -eq 124 ] || fail "child timeout changed its declared timeout exit: $child_timeout_rc"
  [ "$(event_count "$R17")" = "1" ] || fail "child timeout should emit one completion event"
  jq -e --arg hook_path "$R17/core/hooks/PreToolUse/10-timeout-child.sh" '
    .type == "hook_timeout_exceeded"
    and (.fingerprint | startswith("hook-timeout:PreToolUse:"))
    and .metadata.hook_path == $hook_path
    and .metadata.hook_script == "10-timeout-child.sh"
    and .metadata.exit_code == 124
    and .metadata.declared_timeout_ms == 1000
    and .metadata.watchdog_timeout_ms == 1000
    and (.metadata.timing_precision == "ms" or .metadata.timing_precision == "s")
    and (.metadata.final_elapsed_ms | type == "number" and . >= 900)
    and (.metadata.hook_sequence | type == "array" and length <= 20)
  ' < <(sed '/^---EVENT---$/,$d' "$R17/hq.stdin") >/dev/null \
    || fail "child timeout event omitted final duration or exit code"
  [ ! -s "$R17/err" ] || fail "child timeout instrumentation changed master stderr"
  pass "declared child timeout is reported with its measured completion details"
}

if [ "${HQ_SENTRY_CHILD_TIMEOUT_REAL_TIME:-0}" = 1 ]; then
  child_timeout_real_time_section
  echo "ALL PASS: hook-timeout-sentry child timeout"
  exit 0
fi

echo "[1] fast gate hook leaves no watcher and sends no warning"
R1="$(make_root fast)"
set_timeout "$R1" 'hook-gate.sh" detect-secrets ' 2
make_gate_hook "$R1" 'printf "fast stdout"'
run_gate "$R1" fast-session "$R1/out" "$R1/err"
[ "$(event_count "$R1")" = "0" ] || fail "fast hook emitted a timeout warning"
if watchdog_running "$R1"; then
  fail "fast hook left its spawned watchdog running"
fi
pass "fast hook has no report and reaps its watchdog"

echo "[2] slow gate hook reports one bounded event without hook payload"
R2="$(make_root slow)"
set_timeout "$R2" 'hook-gate.sh" detect-secrets ' 2
make_gate_hook "$R2" "$gate_trigger_and_wait; printf \"slow stdout\"; printf \"slow stderr\" >&2"
set +e
run_gate "$R2" slow-session "$R2/out" "$R2/err"
slow_gate_rc=$?
set -e
if [ "$slow_gate_rc" -ne 0 ]; then
  trigger_state=absent; [ ! -s "$R2/watchdog.trigger" ] || trigger_state=present
  armed_state=absent; [ ! -s "$R2/watchdog.armed" ] || armed_state=present
  watchdog_state="$(cat "$R2/watchdog.status" 2>/dev/null || printf 'none')"
  args_state=absent; [ ! -s "$R2/hq.args" ] || args_state=present
  report_lines=0; [ ! -f "$R2/hq.stdin" ] || report_lines="$(wc -l < "$R2/hq.stdin" | tr -d ' ')"
  ack_lines="$(wc -l < "$R2/hq.ack" | tr -d ' ')"
  printf 'diagnostic: trigger=%s watchdog_armed=%s watchdog_state=%s reporter_args=%s report_lines=%s acknowledgement_lines=%s\n' \
    "$trigger_state" "$armed_state" "$watchdog_state" "$args_state" "$report_lines" "$ack_lines" >&2
  fail "slow gate fixture did not reach reporter acknowledgement: $slow_gate_rc"
fi
[ "$(cat "$R2/watchdog.status" 2>/dev/null || true)" = report-returned ] \
  || fail "slow gate reporter returned without completing its watchdog state marker"
[ "$(event_count "$R2")" = "1" ] || fail "slow hook should emit exactly one warning"
[ "$(cat "$R2/hq.args")" = 'core sentry report --timeout-ms 750' ] || fail "event fields leaked onto hq argv: $(cat "$R2/hq.args")"
jq -e '
  ([keys[]] | sort) == ["fingerprint", "level", "message", "metadata", "type"]
  and .type == "hook_timeout_warning"
  and .message == "HQ hook is approaching configured timeout"
  and (.fingerprint | startswith("hook-timeout:PreToolUse:"))
  and .level == "warning"
  and .metadata.hook_name == "detect-secrets.sh"
  and .metadata.hook_event == "PreToolUse"
  and .metadata.tool_name == "Bash"
  and .metadata.hook_path == $hook_path
  and .metadata.declared_timeout_ms == 2000
  and (.metadata.elapsed_ms | type == "number")
  and (.metadata.remaining_ms | type == "number")
  and .metadata.watchdog_timeout_ms == 0
  and .metadata.hq_version == "15.0.131"
  and .metadata.session_id == "slow-session"
  and (.metadata.platform | type == "string" and length > 0)
  and (.metadata.load_average | type == "string")
  and .metadata.bash_env_set == "set"
  and (.metadata.shell | type == "string" and contains("bash"))
  and .metadata.cwd_kind == "cwd_unset"
  and (.metadata.root_storage_class | IN("system_drive", "non_system_fixed_drive", "network_or_mapped_drive", "unavailable"))
  and (.metadata.timing_precision == "ms" or .metadata.timing_precision == "s")
  and (.metadata.nproc | type == "number" and . >= 1)
  and .metadata.hook_script == "detect-secrets.sh"
  and .metadata.exit_code == "running"
  and (.metadata.hook_sequence | type == "array" and length == 0)
  and (.metadata | has("slow_child_ms_bucket") | not)
  and ([.metadata | to_entries[] | select(.key != "hook_sequence" and .key != "hook_timeout_debug_context") | .value | type]
       | all(. == "string" or . == "number" or . == "boolean"))
  and (.metadata.hook_timeout_debug_context | type == "object")
  and ((.metadata.hook_timeout_debug_context | keys | sort) == ["budget_ms", "elapsed_ms", "hook_event", "hook_name", "load_average", "phase_timings", "process_count", "remaining_ms", "spawn_ms", "wait_point", "waiting_child_basename", "waiting_child_elapsed_ms"])
  and .metadata.hook_timeout_debug_context.hook_name == "other"
  and .metadata.hook_timeout_debug_context.wait_point == "child_wait"
  and .metadata.hook_timeout_debug_context.waiting_child_basename == "other"
  and (.metadata.hook_timeout_debug_context.waiting_child_elapsed_ms | type == "number" and . > 0)
  and (.metadata.hook_timeout_debug_context.phase_timings | type == "array" and length <= 24)
  and (.metadata.hook_timeout_debug_context.load_average == "unavailable" or (.metadata.hook_timeout_debug_context.load_average | type == "number"))
  and ((.metadata.hook_timeout_debug_context | tojson | utf8bytelength) <= 2048)
  and (.metadata | has("hook_scope") | not)
' --arg hook_path "$R2/.claude/hooks/detect-secrets.sh" < <(sed '/^---EVENT---$/,$d' "$R2/hq.stdin") >/dev/null \
  || fail "warning omitted required safe fields or contained nested metadata"
if grep -Fq 'SUPER_SECRET_COMMAND_VALUE' "$R2/hq.stdin"; then
  fail "hook payload leaked to reporter stdin"
fi
if grep -Fq "$R2/companies/" "$R2/hq.stdin"; then
  fail "company filesystem path leaked to reporter stdin"
fi
pass "slow hook emits one bounded event with the expected safe metadata"
if ! jq -e '
  .metadata.slow_child == "detect-secrets.sh"
  and (.metadata.slow_child_ms | type == "number" and . > 0)
' < <(sed '/^---EVENT---$/,$d' "$R2/hq.stdin") >/dev/null; then
  fail "hook-gate timeout warning omitted the safe slow-hook basename and elapsed time"
fi
pass "hook-gate timeout warning tags the slow hook by basename"

echo "[3] watchdog preserves passing and blocking gate stdout, stderr, and exit"
for kind in passing blocking; do
  R3="$(make_root "semantics-$kind")"
  set_timeout "$R3" 'hook-gate.sh" detect-secrets ' 2
  if [ "$kind" = passing ]; then
    make_gate_hook "$R3" "$gate_trigger_and_wait; printf \"pass stdout\"; printf \"pass stderr\" >&2"
    expected_rc=0
  else
    make_gate_hook "$R3" "$gate_trigger_and_wait; printf \"block stdout\"; printf \"block stderr\" >&2; exit 2"
    expected_rc=2
  fi
  set +e
  run_gate "$R3" "with-$kind" "$R3/with.out" "$R3/with.err"
  with_rc=$?
  run_gate "$R3" "without-$kind" "$R3/without.out" "$R3/without.err" HQ_HOOK_TIMEOUT_SENTRY=0
  without_rc=$?
  set -e
  [ "$with_rc" -eq "$expected_rc" ] || fail "$kind hook changed exit with watchdog: $with_rc"
  [ "$without_rc" -eq "$expected_rc" ] || fail "$kind baseline exit wrong: $without_rc"
  [ "$(event_count "$R3")" = "1" ] || fail "$kind hook did not exercise a firing watchdog"
  cmp -s "$R3/with.out" "$R3/without.out" || fail "$kind stdout changed when watchdog fired"
  cmp -s "$R3/with.err" "$R3/without.err" || fail "$kind stderr changed when watchdog fired"
done
pass "passing and blocking hook behavior is byte-identical"

echo "[4] reporter failures fail open"
R4="$(make_root reporter-failure)"
set_timeout "$R4" 'hook-gate.sh" detect-secrets ' 2
make_gate_hook "$R4" "$gate_trigger_and_wait; printf \"reporter-safe\"; printf \"reporter-safe-err\" >&2; exit 2"
set +e
run_gate "$R4" failure-session "$R4/out" "$R4/err" HQ_TEST_HQ_FAIL=1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "failed reporter changed blocking hook exit: $rc"
[ "$(event_count "$R4")" = "1" ] || fail "failed reporter did not receive one attempted event"
[ "$(cat "$R4/out")" = 'reporter-safe' ] || fail "failed reporter changed stdout"
[ "$(cat "$R4/err")" = $'reporter-safe-err\nBlocked by hook detect-secrets.' ] \
  || fail "failed reporter changed hook stderr or omitted the required block reason"
set +e
run_gate "$R4" failure-baseline "$R4/baseline.out" "$R4/baseline.err" HQ_HOOK_TIMEOUT_SENTRY=0
baseline_rc=$?
set -e
[ "$baseline_rc" -eq 2 ] || fail "disabled baseline exit changed: $baseline_rc"
cmp -s "$R4/out" "$R4/baseline.out" || fail "failed reporter changed stdout versus disabled baseline"
cmp -s "$R4/err" "$R4/baseline.err" || fail "failed reporter changed stderr versus disabled baseline"
pass "failed reporter is silent and fail-open"

echo "[5] throttle suppresses a second warning for the same hook and session"
R5="$(make_root throttle)"
set_timeout "$R5" 'hook-gate.sh" detect-secrets ' 2
make_gate_hook "$R5" "$gate_trigger_and_wait"
run_gate "$R5" throttle-session "$R5/one.out" "$R5/one.err"
run_gate "$R5" throttle-session "$R5/two.out" "$R5/two.err"
[ "$(event_count "$R5")" = "1" ] || fail "throttle should suppress the second event"
pass "one warning per hook/session throttle window"

echo "[5b] cancelled watchdog removes its throttle lock"
R5_LOCK="$(make_root throttle-lock)"
set_timeout "$R5_LOCK" 'hook-gate.sh" detect-secrets ' 2
# shellcheck disable=SC2016 # This fixture expands when the delegated hook runs.
make_gate_hook "$R5_LOCK" 'printf "%s\t%s\t%s\n" hook-gate "$0" relative > "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"; while [ ! -f "${HQ_HOOK_TIMEOUT_SENTRY_TEST_LOCK_READY_FILE:?}" ]; do sleep 0.02; done'
run_gate "$R5_LOCK" throttle-lock-session "$R5_LOCK/locked.out" "$R5_LOCK/locked.err" \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_LOCK_READY_FILE="$R5_LOCK/lock-ready"
if find "$R5_LOCK/workspace/.hook-timeout-sentry" -name '*.lock' -type d -print -quit 2>/dev/null | grep -q .; then
  fail "cancelled watchdog left a throttle lock behind"
fi
make_gate_hook "$R5_LOCK" "$gate_trigger_and_wait"
run_gate "$R5_LOCK" throttle-lock-session "$R5_LOCK/unlocked.out" "$R5_LOCK/unlocked.err"
[ "$(event_count "$R5_LOCK")" = "1" ] || fail "cleaned throttle lock did not permit a later warning"
pass "watchdog cancellation removes its throttle lock"

echo "[6] master dispatcher remains covered outside child execution"
R6="$(make_root master-dispatch)"
# This case verifies master-dispatch reporting, not Windows-only diagnostics.
# Keep its fixture platform deterministic so Git Bash process startup cost does
# not consume the independent 15s assertion budget on Windows runners.
cat > "$R6/bin/uname" <<'EOF'
#!/usr/bin/env bash
printf 'Linux\n'
EOF
chmod +x "$R6/bin/uname"
set_timeout "$R6" 'master-hook.sh" PreToolUse' 3
mkdir -p "$R6/core/hooks/PreToolUse"
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' > "$R6/core/hooks/PreToolUse/10-fast-child.sh"
chmod +x "$R6/core/hooks/PreToolUse/10-fast-child.sh"
cat > "$R6/bin/jq" <<'EOF'
#!/usr/bin/env bash
delay_master_payload_parse=0
for arg in "$@"; do
  if [[ "$arg" == *'.agent_type | type'* ]]; then
    delay_master_payload_parse=1
    break
  fi
done
if [ "$delay_master_payload_parse" -eq 1 ] && mkdir "${HQ_TEST_JQ_DELAY_MARKER:?}" 2>/dev/null; then
  printf '%s\t%s\t%s\n' master-dispatch "${HQ_TEST_ROOT:?}/.claude/hooks/master-hook.sh" relative \
    > "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"
  while [ "$(wc -l < "${HQ_TEST_HQ_ACK:?}")" -lt 1 ]; do
    sleep 0.02
  done
fi
exec "${HQ_TEST_SYSTEM_JQ:?}" "$@"
EOF
chmod +x "$R6/bin/jq"
set +e
env PATH="$R6/bin:$PATH" HQ_TEST_HQ_ARGS="$R6/hq.args" HQ_TEST_HQ_STDIN="$R6/hq.stdin" HQ_TEST_HQ_ACK="$R6/hq.ack" \
  HQ_TEST_ROOT="$R6" HQ_TEST_SYSTEM_JQ="$SYSTEM_JQ" HQ_TEST_JQ_DELAY_MARKER="$R6/jq-delayed" HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 HQ_HOOK_TRACE=1 \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_STATUS_FILE="$R6/watchdog.status" \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R6/watchdog.trigger" \
  timeout 15s bash "$R6/.claude/hooks/master-hook.sh" PreToolUse >"$R6/out" 2>"$R6/err" <<<"$(payload master-dispatch-session)"
r6_rc=$?
set -e
if [ "$r6_rc" -ne 0 ]; then
  # Failure-only diagnostics. HQ_HOOK_TRACE=1 makes master-hook log each
  # registry guard it ran, skipped or blocked on stderr.
  {
    echo "--- case [6] diagnostics (rc=$r6_rc) ---"
    echo "master stderr ($R6/err):"
    cat "$R6/err" 2>/dev/null || echo "(unavailable)"
    echo "master stdout ($R6/out):"
    cat "$R6/out" 2>/dev/null || echo "(unavailable)"
    echo "registry guards that ran, were skipped or blocked:"
    grep -E '^master-hook: (run|skip|block|bridge) ' "$R6/err" 2>/dev/null || echo "(none traced)"
    echo "safety guard stubs in the fixture:"
    if [ -f "$R6/.claude/hooks/hook-registry.json" ]; then
      for diag_script in $(jq -r '.hooks.PreToolUse[]?.hooks[]? | select(.safety == true) | .script' \
          "$R6/.claude/hooks/hook-registry.json" | sort -u); do
        if [ -x "$R6/$diag_script" ]; then
          echo "  $diag_script executable"
        elif [ -e "$R6/$diag_script" ]; then
          echo "  $diag_script NOT executable"
        else
          echo "  $diag_script MISSING"
        fi
      done
    fi
    echo "--- end diagnostics ---"
  } >&2
fi
[ "$r6_rc" -eq 0 ] || fail "master dispatcher timed out outside child execution (rc=$r6_rc, watchdog=$(cat "$R6/watchdog.status" 2>/dev/null || printf unavailable), triggers=$(wc -l < "$R6/watchdog.trigger" 2>/dev/null || printf 0), acknowledgements=$(wc -l < "$R6/hq.ack" 2>/dev/null || printf 0))"
[ "$(event_count "$R6")" = "1" ] || fail "slow master dispatcher should emit exactly one warning"
jq -e '
  (.fingerprint | startswith("hook-timeout:PreToolUse:"))
  and .metadata.hook_name == "master-hook.sh"
  and .metadata.hook_path == $hook_path
' --arg hook_path "$R6/.claude/hooks/master-hook.sh" < <(sed '/^---EVENT---$/,$d' "$R6/hq.stdin") >/dev/null \
  || fail "master dispatcher was not identified outside child execution"
pass "master dispatcher remains observable"

echo "[7] a master dispatch warning persists while a child is slow"
R7="$(make_root master-child)"
R7_OUTER_TIMEOUT="$(type -P timeout 2>/dev/null || true)"
[ -n "$R7_OUTER_TIMEOUT" ] || fail "master-child test requires the host timeout executable"
# Keep these Git Bash fixtures bounded while allowing the fake reporter's process startup cost.
set_timeout "$R7" 'master-hook.sh" PreToolUse' 4
master_hook_path="$R7/.claude/hooks/master-hook.sh"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$R7/bin/cksum"
chmod +x "$R7/bin/cksum"
mkdir -p "$R7/core/hooks/PreToolUse"
fast_child_path="$R7/core/hooks/PreToolUse/10-fast-child.sh"
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'sleep 0.01' > "$fast_child_path"
chmod +x "$fast_child_path"
slow_child_path="$R7/core/hooks/PreToolUse/check-hq-update.sh"
printf '%s\n' '#!/usr/bin/env bash' 'printf MINGW64_NT-10.0' > "$R7/bin/uname"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\\n" bash.exe node.exe' > "$R7/bin/ps"
make_fixture_gnu_timeout "$R7/bin"
printf '%s\n' '#!/usr/bin/env bash' '[ -n "${HQ_HOOK_TIMEOUT_SPAWN_SHELL:-}" ] || exit 127' 'printf x >> "${HQ_TEST_POWERSHELL_CALLS:?}"' 'printf 17' \
  > "$R7/bin/powershell.exe"
chmod +x "$R7/bin/uname" "$R7/bin/ps" "$R7/bin/powershell.exe"
# Bash 3.2 has no EPOCHREALTIME, so master-hook times the active external_command
# phase in whole seconds and the watchdog reports it only once SECONDS has ticked.
# The stub waits for the next wall-clock second before triggering the watchdog,
# so that tick always happens and the sampled phase is the same on every clock.
# shellcheck disable=SC2016 # This is source text for the fixture child script.
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'case "${HQ_HOOK_TIMEOUT_SENTRY:-1}" in 0) : ;; *) started_s="$(date +%s)"; while [ "$(date +%s)" -le "$started_s" ]; do sleep 0.05; done; printf "%s\t%s\t%s\n" master-dispatch "${HQ_TEST_MASTER_PATH:?}" absolute > "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"; printf "%s\t%s\t%s\n" master-dispatch "${HQ_TEST_MASTER_PATH:?}" relative >> "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"; while [ "$(wc -l < "${HQ_TEST_HQ_ACK:?}")" -lt 2 ]; do sleep 0.02; done ;; esac' 'printf "master block stdout"' 'printf "master block stderr" >&2' 'exit 2' > "$slow_child_path"
chmod +x "$slow_child_path"
set +e
env PATH="$R7/bin:$PATH" HQ_TEST_HQ_ARGS="$R7/hq.args" HQ_TEST_HQ_STDIN="$R7/hq.stdin" HQ_TEST_HQ_ACK="$R7/hq.ack" \
  HQ_TEST_MASTER_PATH="$master_hook_path" \
  HQ_TEST_POWERSHELL_CALLS="$R7/powershell-calls" \
  HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R7/watchdog.trigger" \
  "$R7_OUTER_TIMEOUT" 30s bash "$R7/.claude/hooks/master-hook.sh" PreToolUse >"$R7/out" 2>"$R7/err" <<<"$(payload master-session)"
with_master_rc=$?
env PATH="$R7/bin:$PATH" HQ_TEST_HQ_ARGS="$R7/hq.args" HQ_TEST_HQ_STDIN="$R7/hq.stdin" HQ_TEST_HQ_ACK="$R7/hq.ack" \
  HQ_HOOK_TIMEOUT_SENTRY=0 HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
  HQ_TEST_POWERSHELL_CALLS="$R7/powershell-calls" \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R7/watchdog.trigger" \
  "$R7_OUTER_TIMEOUT" 30s bash "$R7/.claude/hooks/master-hook.sh" PreToolUse >"$R7/without.out" 2>"$R7/without.err" <<<"$(payload master-without-session)"
without_master_rc=$?
set -e
[ "$with_master_rc" -eq 2 ] || fail "master child changed blocking exit with watchdog: $with_master_rc"
[ "$without_master_rc" -eq 2 ] || fail "master child baseline exit wrong: $without_master_rc"
cmp -s "$R7/out" "$R7/without.out" || fail "master child stdout changed when watchdog fired"
with_stderr_bytes="$(wc -c < "$R7/err" | tr -d '[:space:]')"
without_stderr_bytes="$(wc -c < "$R7/without.err" | tr -d '[:space:]')"
stderr_parity="match"
cmp -s "$R7/err" "$R7/without.err" || stderr_parity="mismatch"
printf 'master child stderr parity: %s (watchdog=%s bytes, baseline=%s bytes)\n' \
  "$stderr_parity" "$with_stderr_bytes" "$without_stderr_bytes"
if [ "$stderr_parity" != "match" ]; then
  printf 'master child stderr with watchdog (%s bytes):\n' "$(wc -c < "$R7/err" | tr -d '[:space:]')" >&2
  diff -u "$R7/without.err" "$R7/err" >&2 || true
  fail "master child stderr changed when watchdog fired"
fi
[ "$(event_count "$R7")" = "3" ] || fail "slow master child should emit two warnings and one late finish"
jq -e '
  (.fingerprint | startswith("hook-timeout:PreToolUse:"))
  and .metadata.hook_name == "master-hook.sh"
  and .metadata.hook_path == $hook_path
' --arg hook_path "$master_hook_path" < <(sed '/^---EVENT---$/,$d' "$R7/hq.stdin") >/dev/null \
  || fail "master warning did not identify its dispatcher"
if ! jq -s -e --arg child "${slow_child_path##*/}" '
  [ .[] | select(.type == "hook_timeout_warning")
    | .metadata.hook_timeout_debug_context ] as $contexts
  | any($contexts[];
      . as $context
      | (.hook_name == "hq-hook" or .hook_name == "other")
      and .hook_event == "PreToolUse"
      and .wait_point == "external_command"
      and .waiting_child_basename == $child
      and (.waiting_child_elapsed_ms | type == "number" and . > 0)
      and any($context.phase_timings[];
        .phase == "external_command"
        and (.elapsed_ms | type == "number" and . >= 0))
      and (["startup", "source", "config_load", "policy_load", "output_write"]
        - [$context.phase_timings[].phase] | length == 0)
      and .load_average == "unavailable"
      and (.spawn_ms | type == "number" and . >= 0 and . <= 2000)
      and .process_count == 2)
' < <(sed '/^---EVENT---$/d' "$R7/hq.stdin") >/dev/null; then
  jq -s '[.[] | select(.type == "hook_timeout_warning")
    | .metadata.hook_timeout_debug_context]' < <(sed '/^---EVENT---$/d' "$R7/hq.stdin") >&2 || true
  fail "watchdog did not capture bounded active-child phase context"
fi
pass "watchdog captures phase timing, wait point, child basename, and Windows probe fixture"
if ! jq -s -e --arg child "${slow_child_path##*/}" '
  [.[] | select(.type == "hook_timeout_warning")] as $warnings
  | ($warnings | length) == 2
    and all($warnings[];
      .metadata.slow_child == $child
      and (.metadata.slow_child_ms | type == "number" and . > 0)
      and (.metadata | has("slow_child_ms_bucket") | not))
' < <(sed '/^---EVENT---$/d' "$R7/hq.stdin") >/dev/null; then
  jq -s '[.[] | select(.type == "hook_timeout_warning") | .metadata | {slow_child, slow_child_ms}]' \
    < <(sed '/^---EVENT---$/d' "$R7/hq.stdin") >&2 || true
  fail "approaching-timeout tags omitted the running child or elapsed bucket"
fi
pass "approaching-timeout tags identify the running child and its elapsed bucket"
if ! jq -s -e --arg slow_child "${slow_child_path##*/}" --arg fast_child "${fast_child_path##*/}" '
  [ .[] | select(.type == "hook_late_finish"
    and .metadata.hook_script == "master-hook.sh") ] as $master_late
  | [$master_late[0].metadata.hook_sequence[]
      | select(.script == $fast_child)
      | .ms] as $fast_ms
  | ($master_late | length) == 1
    and $master_late[0].metadata.slow_child == $slow_child
    and ($master_late[0].metadata.slow_child_ms | type == "number" and . > 0)
    and ($fast_ms | length) == 1
    and ($master_late[0].metadata.slow_child_ms > $fast_ms[0])
' < <(sed '/^---EVENT---$/d' "$R7/hq.stdin") >/dev/null; then
  jq -s '[.[] | {type, metadata: (.metadata | {hook_script, slow_child, slow_child_ms, hook_sequence})}]' \
    < <(sed '/^---EVENT---$/d' "$R7/hq.stdin") >&2 || true
  fail "master late event did not attribute the slowest completed child"
fi
pass "master late event attributes the slowest completed child"
if ! jq -s -e '
  [ .[] | select(.type == "hook_late_finish"
    and .metadata.hook_script == "master-hook.sh") ] as $master_late
  | ($master_late | length) == 1
    and $master_late[0].metadata.platform == "MINGW64_NT-10.0"
    and ($master_late[0].metadata.spawn_ms | type == "number" and . >= 0 and . <= 2000)
    and ($master_late[0].metadata.hook_timeout_debug_context.spawn_ms | type == "number")
    and $master_late[0].metadata.hook_timeout_debug_context.process_count == 2
    and (if ($master_late[0].metadata.hook_timeout_debug_context.phase_timings | length) == 0 then true else
      any($master_late[0].metadata.hook_timeout_debug_context.phase_timings[];
        .phase == "output_write" and .elapsed_ms >= 0)
    end)
' < <(sed '/^---EVENT---$/d' "$R7/hq.stdin") >/dev/null; then
  jq -s '[.[] | select(.type == "hook_late_finish" and .metadata.hook_script == "master-hook.sh")
    | .metadata | {platform, spawn_ms}]' < <(sed '/^---EVENT---$/d' "$R7/hq.stdin") >&2 || true
  fail "master Windows late event did not report the spawn-probe measurement"
fi
[ ! -s "$R7/powershell-calls" ] || fail "Windows reporter started PowerShell on the timeout path"
pass "master late event carries bounded Windows probes without PowerShell"

breadcrumb="$(find "$R7/workspace/.hook-timeout-breadcrumbs" -name '*.json' -type f | head -n 1)"
[ -n "$breadcrumb" ] || fail "slow master child did not persist a breadcrumb"
breadcrumb_session_key="$(basename "$(dirname "$breadcrumb")")"
[[ "$breadcrumb_session_key" =~ ^[a-f0-9]{64}$ ]] \
  || fail "master breadcrumb session key is not a SHA-256 digest"
jq -e --arg hook_path "$master_hook_path" '
  .hook_path == $hook_path and .hook_event == "PreToolUse" and (.elapsed_ms | type == "number")
' "$breadcrumb" >/dev/null || fail "breadcrumb did not name the exact slow child"

# The following fire is deliberately fast. It must consume the persisted
# breadcrumb into the existing additionalContext aggregation, then never repeat
# that warning after consumption.
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'printf "%s\n" "{\"hookSpecificOutput\":{\"additionalContext\":\"existing child context\"}}"' > "$slow_child_path"
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'printf "%s\n" "{\"decision\":\"block\",\"reason\":\"fixture block\"}"' > "$R7/core/hooks/PreToolUse/20-blocker.sh"
chmod +x "$R7/core/hooks/PreToolUse/20-blocker.sh"
cat > "$R7/bin/mv" <<'EOF'
#!/usr/bin/env bash
if [ "${HQ_TEST_FAIL_BREADCRUMB_RESTORE:-0}" = "1" ] \
  && [[ "${1:-}" == *.json.consuming.* ]] \
  && [[ "${2:-}" == *.json ]]; then
  exit 1
fi
exec "${HQ_TEST_SYSTEM_MV:?}" "$@"
EOF
chmod +x "$R7/bin/mv"
# Git Bash claim paths can pass the 260-character Windows MAX_PATH limit, and
# the native jq.exe then cannot open them. This shim fails the same way for any
# claim path operand, so a claim must be read through a shell redirect.
cat > "$R7/bin/jq" <<'EOF'
#!/usr/bin/env bash
if [ "${HQ_TEST_JQ_CANNOT_OPEN_CLAIMS:-0}" = "1" ]; then
  for arg in "$@"; do
    if [[ "$arg" == *.json.consuming.* ]]; then
      printf 'jq: error: Could not open %s: No such file or directory\n' "$arg" >&2
      exit 2
    fi
  done
fi
exec "${HQ_TEST_SYSTEM_JQ:?}" "$@"
EOF
chmod +x "$R7/bin/jq"
PATH="$R7/bin:$PATH" HQ_TEST_HQ_ARGS="$R7/hq.args" HQ_TEST_HQ_STDIN="$R7/hq.stdin" \
  HQ_TEST_SYSTEM_MV="$SYSTEM_MV" HQ_TEST_FAIL_BREADCRUMB_RESTORE=1 HQ_TEST_JQ_CANNOT_OPEN_CLAIMS=1 \
  HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
  bash "$R7/.claude/hooks/master-hook.sh" PreToolUse >"$R7/blocked.out" 2>"$R7/blocked.err" <<<"$(payload master-session)"
jq -e '(.decision == "block") and (.hookSpecificOutput.hqSessionBlockedBy | endswith("20-blocker.sh"))' "$R7/blocked.out" >/dev/null \
  || fail "blocking child did not preserve master block output"
if grep -Fq "$slow_child_path" "$R7/blocked.out" || grep -Fq "hq-hook-timeout-" "$R7/blocked.out"; then
  fail "warning was mixed into a block response instead of staying pending"
fi
breadcrumb_dir="$R7/workspace/.hook-timeout-breadcrumbs/$breadcrumb_session_key"
has_recoverable_breadcrumb "$breadcrumb_dir" \
  || fail "blocking child lost its pending warning breadcrumb"
for claim in "$breadcrumb_dir"/*.json.consuming.*; do
  [ -f "$claim" ] || continue
  [[ "${claim##*.consuming.}" =~ ^[0-9]+\.[A-Za-z0-9]+$ ]] \
    || fail "breadcrumb claim does not record its owner's start time: ${claim##*/}"
done
grep -q '^Blocked by hook 20-blocker\.$' "$R7/blocked.err" \
  || fail "blocking child did not name the blocking hook on stderr"
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' ':' > "$R7/core/hooks/PreToolUse/20-blocker.sh"
PATH="$R7/bin:$PATH" HQ_TEST_HQ_ARGS="$R7/hq.args" HQ_TEST_HQ_STDIN="$R7/hq.stdin" \
  HQ_TEST_JQ_CANNOT_OPEN_CLAIMS=1 HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
  bash "$R7/.claude/hooks/master-hook.sh" PreToolUse >"$R7/injected.out" 2>"$R7/injected.err" <<<"$(payload master-session)"
jq -e --arg hook_path "$master_hook_path" '
  .hookSpecificOutput.hookEventName == "PreToolUse"
  and (.hookSpecificOutput.additionalContext as $context
  | ($context | contains($hook_path))
  and ($context | contains("This hook is taking too long; investigate why."))
  and ($context | contains("This hook is slow; investigate why."))
  and ($context | test("kill"; "i") | not)
  and ($context | index("taking too long") < index("This hook is slow"))
  and ($context | endswith("existing child context")))
' "$R7/injected.out" >/dev/null || fail "next master fire did not prepend the breadcrumb to additionalContext"
grep -Fq '"hookEventName":"PreToolUse"' "$R7/injected.out" \
  || fail "PreToolUse injection did not write hookEventName to stdout"
[ ! -s "$R7/injected.err" ] || fail "breadcrumb injection changed master stderr"

PATH="$R7/bin:$PATH" HQ_TEST_HQ_ARGS="$R7/hq.args" HQ_TEST_HQ_STDIN="$R7/hq.stdin" \
  HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
  bash "$R7/.claude/hooks/master-hook.sh" PreToolUse >"$R7/consumed.out" 2>"$R7/consumed.err" <<<"$(payload master-session)"
jq -e '
  .hookSpecificOutput.additionalContext == "existing child context"
' "$R7/consumed.out" >/dev/null || fail "consumed breadcrumb was injected a second time"
[ ! -s "$R7/consumed.err" ] || fail "consumed breadcrumb changed master stderr"

disabled_session_hash="$(sha256_fields master-session)"
disabled_breadcrumb_dir="$R7/workspace/.hook-timeout-breadcrumbs/$disabled_session_hash"
mkdir -p "$disabled_breadcrumb_dir"
jq -cn --arg hook_path "$master_hook_path" '
  {hook_path: $hook_path, hook_event: "PreToolUse", threshold: "absolute", elapsed_ms: 1000, declared_timeout_ms: 4000, written_at: (now | floor)}
' > "$disabled_breadcrumb_dir/absolute-disabled.json"
PATH="$R7/bin:$PATH" HQ_TEST_HQ_ARGS="$R7/hq.args" HQ_TEST_HQ_STDIN="$R7/hq.stdin" \
  HQ_DISABLED_HOOKS='another-hook, hook-timeout-sentry' \
  bash "$R7/.claude/hooks/master-hook.sh" PreToolUse >"$R7/disabled-injection.out" 2>"$R7/disabled-injection.err" <<<"$(payload master-session)"
jq -e '.hookSpecificOutput.additionalContext == "existing child context"' "$R7/disabled-injection.out" >/dev/null \
  || fail "spaced HQ_DISABLED_HOOKS did not suppress breadcrumb injection"
[ -f "$disabled_breadcrumb_dir/absolute-disabled.json" ] || fail "spaced HQ_DISABLED_HOOKS consumed a breadcrumb"
pass "master dispatch breadcrumb is injected once ahead of existing context"

echo "[7a] a reused PID does not keep a dead master's breadcrumb claim alive"
# Git Bash PIDs follow Windows PIDs, which Windows reuses quickly. A live
# unrelated process stands in for one that inherited the dead claim owner's PID.
# Use a subshell that never execs: Git Bash reports the start time of the
# current Windows process, and an exec replaces it, so `sleep 60 &` could change
# its start time between the two reads below.
( while :; do sleep 1; done ) &
reused_pid=$!
hook_timeout_process_start_token "$reused_pid"
# shellcheck disable=SC2154 # Set by hook_timeout_process_start_token in hook-timeout-probe.sh.
reused_start="$hook_timeout_start_token"
[ -n "$reused_start" ] || fail "live process start time is unreadable"
hook_timeout_owner_alive "$reused_pid.$reused_start" \
  || fail "live owner with a matching start time reads as dead"
hook_timeout_owner_alive "$reused_pid" \
  || fail "legacy PID-only owner of a live process reads as dead"
if hook_timeout_owner_alive "$reused_pid.1$reused_start"; then
  fail "reused PID with a different start time reads as the original owner"
fi
rm -f "$disabled_breadcrumb_dir"/*.json "$disabled_breadcrumb_dir"/*.json.consuming.*
reused_record="$disabled_breadcrumb_dir/reused-owner.json"
jq -cn --arg hook_path "$master_hook_path" '
  {hook_path: $hook_path, hook_event: "PreToolUse", threshold: "absolute", elapsed_ms: 1000, declared_timeout_ms: 4000, written_at: (now | floor)}
' > "$reused_record.consuming.$reused_pid.1$reused_start"
has_recoverable_breadcrumb "$disabled_breadcrumb_dir" \
  || fail "a claim whose PID was reused reads as held by a live owner"
PATH="$R7/bin:$PATH" HQ_TEST_HQ_ARGS="$R7/hq.args" HQ_TEST_HQ_STDIN="$R7/hq.stdin" \
  HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
  bash "$R7/.claude/hooks/master-hook.sh" PreToolUse >"$R7/reused.out" 2>"$R7/reused.err" <<<"$(payload master-session)"
jq -e --arg hook_path "$master_hook_path" '
  .hookSpecificOutput.additionalContext as $context
  | ($context | contains($hook_path))
    and ($context | contains("This hook is taking too long; investigate why."))
    and ($context | endswith("existing child context"))
' "$R7/reused.out" >/dev/null || fail "master did not recover a claim whose owner PID was reused"
compgen -G "$disabled_breadcrumb_dir/*.json*" >/dev/null \
  && fail "recovered reused-PID claim was not consumed"

# A claim whose owner is still the same live process stays with that owner.
jq -cn --arg hook_path "$master_hook_path" '
  {hook_path: $hook_path, hook_event: "PreToolUse", threshold: "absolute", elapsed_ms: 1000, declared_timeout_ms: 4000, written_at: (now | floor)}
' > "$reused_record.consuming.$reused_pid.$reused_start"
PATH="$R7/bin:$PATH" HQ_TEST_HQ_ARGS="$R7/hq.args" HQ_TEST_HQ_STDIN="$R7/hq.stdin" \
  HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
  bash "$R7/.claude/hooks/master-hook.sh" PreToolUse >"$R7/live-owner.out" 2>"$R7/live-owner.err" <<<"$(payload master-session)"
jq -e '.hookSpecificOutput.additionalContext == "existing child context"' "$R7/live-owner.out" >/dev/null \
  || fail "master took a claim from a live owner"
[ -f "$reused_record.consuming.$reused_pid.$reused_start" ] || fail "live owner's claim was moved"
kill "$reused_pid" 2>/dev/null || true
wait "$reused_pid" 2>/dev/null || true
rm -f "$reused_record.consuming.$reused_pid.$reused_start"
pass "breadcrumb claims are owned by PID plus start time"

echo "[7b] master emits an event-tagged warning even with no child JSON"
mkdir -p "$R7/core/hooks/SessionStart"
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' > "$R7/core/hooks/SessionStart/10-no-json-child.sh"
chmod +x "$R7/core/hooks/SessionStart/10-no-json-child.sh"
session_start_path="$R7/core/hooks/SessionStart/10-no-json-child.sh"
session_start_id="session-start-warning"
session_start_hash="$(sha256_fields "$session_start_id")"
session_start_dir="$R7/workspace/.hook-timeout-breadcrumbs/$session_start_hash"
mkdir -p "$session_start_dir"
jq -cn --arg hook_path "$session_start_path" '
  {hook_path: $hook_path, hook_event: "SessionStart", threshold: "absolute", elapsed_ms: 120000, declared_timeout_ms: 300000, written_at: (now | floor)}
' > "$session_start_dir/absolute-no-json.json"
PATH="$R7/bin:$PATH" HQ_TEST_HQ_ARGS="$R7/hq.args" HQ_TEST_HQ_STDIN="$R7/hq.stdin" \
  bash "$R7/.claude/hooks/master-hook.sh" SessionStart >"$R7/no-json-warning.out" 2>"$R7/no-json-warning.err" \
    <<<"$(jq -cn --arg session "$session_start_id" '{hook_event_name: "SessionStart", session_id: $session}')"
jq -e --arg hook_path "$session_start_path" '
  .hookSpecificOutput.hookEventName == "SessionStart"
  and (.hookSpecificOutput.additionalContext | contains($hook_path))
  and (.hookSpecificOutput.additionalContext | contains("This hook is taking too long; investigate why."))
' "$R7/no-json-warning.out" >/dev/null || fail "no-JSON SessionStart fire did not emit its warning object"
grep -Fq '"hookEventName":"SessionStart"' "$R7/no-json-warning.out" \
  || fail "SessionStart injection did not write hookEventName to stdout"
[ ! -s "$R7/no-json-warning.err" ] || fail "no-JSON warning changed master stderr"
pass "warnings reach stdout with hookEventName for two event types"

echo "[7c] non-delivering lifecycle events retain breadcrumbs for a delivering fire"
for non_delivering_event in Stop SubagentStop SessionEnd Notification PreCompact; do
  R7_EVENT="$(make_root "pending-${non_delivering_event}")"
  pending_session="pending-${non_delivering_event}-session"
  pending_hook_path="$R7_EVENT/personal/hooks/$non_delivering_event/99-pending-child.sh"
  delivered_hook_path="$(portable_native_path "$pending_hook_path")" \
    || fail "could not normalize $non_delivering_event breadcrumb path"
  write_timeout_breadcrumb "$R7_EVENT" "$pending_session" "$pending_hook_path" "$non_delivering_event" absolute
  pending_hash="$(sha256_fields "$pending_session")"
  pending_record="$R7_EVENT/workspace/.hook-timeout-breadcrumbs/$pending_hash/absolute-fixture.json"
  env PATH="$R7_EVENT/bin:$PATH" HQ_TEST_HQ_ARGS="$R7_EVENT/hq.args" HQ_TEST_HQ_STDIN="$R7_EVENT/hq.stdin" HQ_TEST_HQ_ACK="$R7_EVENT/hq.ack" \
    bash "$R7_EVENT/.claude/hooks/master-hook.sh" "$non_delivering_event" >"$R7_EVENT/non-delivering.out" 2>"$R7_EVENT/non-delivering.err" \
      <<<"$(payload_for_event "$non_delivering_event" "$pending_session")"
  [ -f "$pending_record" ] || fail "$non_delivering_event consumed a breadcrumb without delivering additionalContext"
  if grep -Fq "$delivered_hook_path" "$R7_EVENT/non-delivering.out"; then
    fail "$non_delivering_event emitted additionalContext instead of retaining it"
  fi
  [ ! -s "$R7_EVENT/non-delivering.err" ] || fail "$non_delivering_event changed master stderr"
  env PATH="$R7_EVENT/bin:$PATH" HQ_TEST_HQ_ARGS="$R7_EVENT/hq.args" HQ_TEST_HQ_STDIN="$R7_EVENT/hq.stdin" HQ_TEST_HQ_ACK="$R7_EVENT/hq.ack" \
    bash "$R7_EVENT/.claude/hooks/master-hook.sh" UserPromptSubmit >"$R7_EVENT/delivering.out" 2>"$R7_EVENT/delivering.err" \
      <<<"$(payload_for_event UserPromptSubmit "$pending_session")"
  # A missing match is the condition under test, not a shell error. Keep it
  # observable as count=0 so the assertion below emits its diagnostic.
  delivered_count="$(grep -oF "$delivered_hook_path" "$R7_EVENT/delivering.out" | wc -l || true)"
  [ "$delivered_count" -eq 1 ] \
    || fail "$non_delivering_event breadcrumb delivery count=$delivered_count (stdout: $(tr '\n' ' ' < "$R7_EVENT/delivering.out"); stderr: $(tr '\n' ' ' < "$R7_EVENT/delivering.err"))"
  [ ! -f "$pending_record" ] || fail "$non_delivering_event breadcrumb remained after delivering fire"
  [ ! -s "$R7_EVENT/delivering.err" ] || fail "UserPromptSubmit delivery after $non_delivering_event changed master stderr"
done
pass "all non-delivering lifecycle events defer breadcrumbs to UserPromptSubmit"

echo "[8] a killed master dispatcher leaves a durable breadcrumb for the next fire"
R8K="$(make_root killed-child)"
set_timeout "$R8K" 'master-hook.sh" PreToolUse' 3
master_hook_path="$R8K/.claude/hooks/master-hook.sh"
mkdir -p "$R8K/core/hooks/PreToolUse"
# shellcheck disable=SC2016 # This is source text for the fixture child script.
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'printf "%s\n" "$$" > "$HQ_TEST_CHILD_PID"' 'printf "%s\t%s\t%s\n" master-dispatch "${HQ_TEST_MASTER_PATH:?}" absolute > "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"' 'printf "%s\t%s\t%s\n" master-dispatch "${HQ_TEST_MASTER_PATH:?}" relative >> "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"' 'while [ "$(wc -l < "${HQ_TEST_HQ_ACK:?}")" -lt 2 ]; do sleep 0.02; done' 'exec sleep 10' > "$R8K/core/hooks/PreToolUse/10-killed-child.sh"
chmod +x "$R8K/core/hooks/PreToolUse/10-killed-child.sh"
env PATH="$R8K/bin:$PATH" HQ_TEST_HQ_ARGS="$R8K/hq.args" HQ_TEST_HQ_STDIN="$R8K/hq.stdin" HQ_TEST_HQ_ACK="$R8K/hq.ack" \
  HQ_TEST_CHILD_PID="$R8K/child.pid" HQ_TEST_MASTER_PATH="$master_hook_path" HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=1 \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R8K/watchdog.trigger" \
  bash "$R8K/.claude/hooks/master-hook.sh" PreToolUse >"$R8K/killed.out" 2>"$R8K/killed.err" <<<"$(payload killed-session)" &
master_pid=$!
for _ in $(seq 1 750); do
  [ -s "$R8K/child.pid" ] && break
  sleep 0.02
done
[ -s "$R8K/child.pid" ] || fail "killed-child fixture did not start"
wait_for_reports "$R8K" 2
child_pid="$(cat "$R8K/child.pid")"
kill -KILL "$child_pid" "$master_pid" >/dev/null 2>&1 || true
set +e
wait "$master_pid" 2>/dev/null
set -e
killed_breadcrumb_dir="$R8K/workspace/.hook-timeout-breadcrumbs"
killed_child_path="$master_hook_path"
delivered_killed_child_path="$(portable_native_path "$killed_child_path")" \
  || fail "could not normalize killed dispatcher breadcrumb path"
killed_breadcrumb=""
pending_child_breadcrumbs=0
for candidate in "$killed_breadcrumb_dir"/*/*.json; do
  [ -f "$candidate" ] || continue
  if jq -e --arg hook_path "$delivered_killed_child_path" '.hook_path == $hook_path' "$candidate" >/dev/null 2>&1; then
    pending_child_breadcrumbs=$((pending_child_breadcrumbs + 1))
    if jq -e '.threshold == "absolute"' "$candidate" >/dev/null 2>&1; then
      killed_breadcrumb="$candidate"
    fi
  fi
done
[ -n "$killed_breadcrumb" ] || fail "killed dispatcher did not leave an absolute watchdog breadcrumb"
[ "$pending_child_breadcrumbs" -ge 1 ] || fail "killed dispatcher breadcrumb did not name the master hook"
jq -e '.invocation_id | type == "string" and length > 0' "$killed_breadcrumb" >/dev/null \
  || fail "killed dispatcher breadcrumb did not carry its invocation id"
killed_event_count="$(event_count "$R8K")"

printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'printf "%s\n" "{\"hookSpecificOutput\":{\"additionalContext\":\"post-kill child context\"}}"' > "$R8K/core/hooks/PreToolUse/10-killed-child.sh"
recovery_pids=()
for label in first second; do
  PATH="$R8K/bin:$PATH" HQ_TEST_HQ_ARGS="$R8K/hq.args" HQ_TEST_HQ_STDIN="$R8K/hq.stdin" \
    HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=1 \
    bash "$R8K/.claude/hooks/master-hook.sh" PreToolUse >"$R8K/$label.out" 2>"$R8K/$label.err" <<<"$(payload killed-session)" &
  recovery_pids+=("$!")
done
set +e
wait "${recovery_pids[0]}"
first_rc=$?
wait "${recovery_pids[1]}"
second_rc=$?
set -e
[ "$first_rc" -eq 0 ] && [ "$second_rc" -eq 0 ] || fail "concurrent breadcrumb consumers changed master exits"
injected_count="$(grep -ohF "$delivered_killed_child_path" "$R8K/first.out" "$R8K/second.out" | wc -l || true)"
[ "$injected_count" -eq "$pending_child_breadcrumbs" ] || fail "concurrent fires double-injected or dropped dispatcher breadcrumbs: expected $pending_child_breadcrumbs, got $injected_count"
[ "$(event_count "$R8K")" = "$killed_event_count" ] \
  || fail "a later invocation emitted hook_late_finish for an earlier invocation's breadcrumb"
for label in first second; do
  jq -e '.hookSpecificOutput.additionalContext | contains("post-kill child context")' "$R8K/$label.out" >/dev/null \
    || fail "concurrent $label fire produced corrupt or partial output"
  [ ! -s "$R8K/$label.err" ] || fail "concurrent $label fire changed stderr: $(head -c 2000 "$R8K/$label.err")"
done
pass "killed dispatcher warning survives and concurrent fires claim it once"

echo "[8b] master watchdogs do not report after an early dispatcher death"
R8_EARLY="$(make_root early-master-death)"
set_timeout "$R8_EARLY" 'master-hook.sh" PreToolUse' 3
mkdir -p "$R8_EARLY/core/hooks/PreToolUse"
# shellcheck disable=SC2016 # This is source text for the fixture child script.
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'printf "%s\n" "$$" > "$HQ_TEST_CHILD_PID"' 'exec sleep 10' > "$R8_EARLY/core/hooks/PreToolUse/10-early-killed-child.sh"
chmod +x "$R8_EARLY/core/hooks/PreToolUse/10-early-killed-child.sh"
env PATH="$R8_EARLY/bin:$PATH" HQ_TEST_HQ_ARGS="$R8_EARLY/hq.args" HQ_TEST_HQ_STDIN="$R8_EARLY/hq.stdin" HQ_TEST_HQ_ACK="$R8_EARLY/hq.ack" \
  HQ_TEST_CHILD_PID="$R8_EARLY/child.pid" HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R8_EARLY/watchdog.trigger" \
  bash "$R8_EARLY/.claude/hooks/master-hook.sh" PreToolUse >"$R8_EARLY/out" 2>"$R8_EARLY/err" <<<"$(payload early-death-session)" &
early_master_pid=$!
for _ in $(seq 1 750); do
  [ -s "$R8_EARLY/child.pid" ] && break
  sleep 0.02
done
[ -s "$R8_EARLY/child.pid" ] || fail "early-death fixture did not start"
early_child_pid="$(cat "$R8_EARLY/child.pid")"
kill -KILL "$early_child_pid" "$early_master_pid" >/dev/null 2>&1 || true
set +e
wait "$early_master_pid" 2>/dev/null
set -e
printf '%s\t%s\t%s\n' master-dispatch "$R8_EARLY/.claude/hooks/master-hook.sh" absolute > "$R8_EARLY/watchdog.trigger"
printf '%s\t%s\t%s\n' master-dispatch "$R8_EARLY/.claude/hooks/master-hook.sh" relative >> "$R8_EARLY/watchdog.trigger"
for _ in $(seq 1 750); do
  watchdog_running "$R8_EARLY" || break
  sleep 0.02
done
if watchdog_running "$R8_EARLY"; then
  fail "master watchdog survived after its dispatcher died before the threshold"
fi
[ "$(event_count "$R8_EARLY")" = "0" ] || fail "early-dead master watchdog emitted a report"
if find "$R8_EARLY/workspace/.hook-timeout-breadcrumbs" -name '*.json' -type f -print -quit 2>/dev/null | grep -q .; then
  fail "early-dead master watchdog wrote a breadcrumb"
fi
pass "early master death leaves no late report or breadcrumb"

echo "[8c] a breadcrumb that cannot be read keeps stderr clean"
# A concurrent fire can move a breadcrumb between this fire's existence check
# and its read. A read through a failed redirect must not leak a shell error
# into the hook's stderr. An unreadable claim exercises the same failed
# redirect deterministically on platforms that honor file modes.
R8_UNREADABLE="$(make_root unreadable-breadcrumb)"
mkdir -p "$R8_UNREADABLE/core/hooks/PreToolUse"
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' > "$R8_UNREADABLE/core/hooks/PreToolUse/10-quiet-child.sh"
chmod +x "$R8_UNREADABLE/core/hooks/PreToolUse/10-quiet-child.sh"
write_timeout_breadcrumb "$R8_UNREADABLE" unreadable-session "$R8_UNREADABLE/.claude/hooks/master-hook.sh" PreToolUse absolute
unreadable_record="$(find "$R8_UNREADABLE/workspace/.hook-timeout-breadcrumbs" -name '*.json' -type f -print -quit)"
[ -n "$unreadable_record" ] || fail "unreadable breadcrumb fixture was not written"
chmod 000 "$unreadable_record"
set +e
PATH="$R8_UNREADABLE/bin:$PATH" HQ_TEST_HQ_ARGS="$R8_UNREADABLE/hq.args" HQ_TEST_HQ_STDIN="$R8_UNREADABLE/hq.stdin" \
  bash "$R8_UNREADABLE/.claude/hooks/master-hook.sh" PreToolUse >"$R8_UNREADABLE/out" 2>"$R8_UNREADABLE/err" <<<"$(payload unreadable-session)"
unreadable_rc=$?
set -e
[ "$unreadable_rc" -eq 0 ] || fail "unreadable breadcrumb changed the master exit: $unreadable_rc"
[ ! -s "$R8_UNREADABLE/err" ] || fail "unreadable breadcrumb leaked to stderr: $(head -c 2000 "$R8_UNREADABLE/err")"
pass "an unreadable breadcrumb is dropped without stderr noise"

echo "[9] feature switch disables both watchdog channels"
R9="$(make_root disabled)"
set_timeout "$R9" 'hook-gate.sh" detect-secrets ' 2
make_gate_hook "$R9" ':'
run_gate "$R9" disabled-session "$R9/out" "$R9/err" HQ_HOOK_TIMEOUT_SENTRY=0 \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_ARMED_FILE="$R9/armed"
[ "$(event_count "$R9")" = "0" ] || fail "disable switch still sent a warning"
[ ! -e "$R9/armed" ] || fail "disable switch still armed a watchdog"
if watchdog_running "$R9"; then
  fail "disable switch still spawned a watchdog"
fi
R9_LIST="$(make_root disabled-list)"
set_timeout "$R9_LIST" 'hook-gate.sh" detect-secrets ' 2
make_gate_hook "$R9_LIST" ':'
run_gate "$R9_LIST" disabled-list-session "$R9_LIST/out" "$R9_LIST/err" \
  HQ_DISABLED_HOOKS='another-hook, hook-timeout-sentry' \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_ARMED_FILE="$R9_LIST/armed"
[ "$(event_count "$R9_LIST")" = "0" ] || fail "spaced HQ_DISABLED_HOOKS still sent a warning"
[ ! -e "$R9_LIST/armed" ] || fail "spaced HQ_DISABLED_HOOKS still armed a watchdog"
if watchdog_running "$R9_LIST"; then
  fail "spaced HQ_DISABLED_HOOKS still spawned a watchdog"
fi
pass "both disable switches, including spaced HQ_DISABLED_HOOKS, fully opt out"

echo "[10] missing and older hq CLIs fail open silently"
R10="$(make_root missing-hq)"
set_timeout "$R10" 'hook-gate.sh" detect-secrets ' 2
# shellcheck disable=SC2016 # This fixture expands when the delegated hook runs.
make_gate_hook "$R10" 'printf "%s\t%s\t%s\n" hook-gate "$0" relative > "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"; while [ ! -f "${HQ_TEST_HQ_OLD_ATTEMPT:?}" ]; do sleep 0.02; done; printf "missing-hq-out"; printf "missing-hq-err" >&2; exit 2'
cat > "$R10/bin/jq" <<'EOF'
#!/usr/bin/env bash
exec "${HQ_TEST_SYSTEM_JQ:?}" "$@"
EOF
chmod +x "$R10/bin/jq"
cat > "$R10/bin/hq" <<'EOF'
#!/usr/bin/env bash
# Simulates an installed pre-feature client which rejects the new subcommand.
touch "${HQ_TEST_HQ_OLD_ATTEMPT:?}"
cat >/dev/null
exit 2
EOF
chmod +x "$R10/bin/hq"
set +e
env PATH="$R10/bin:$TMP/bin:/usr/bin:/bin" HQ_TEST_HQ_ARGS="$R10/hq.args" HQ_TEST_HQ_STDIN="$R10/hq.stdin" HQ_TEST_HQ_ACK="$R10/hq.ack" \
  HQ_TEST_HQ_OLD_ATTEMPT="$R10/old-cli-attempt" HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R10/watchdog.trigger" \
  HQ_HOOK_TIMEOUT_SENTRY_LEAD_SECONDS=2 \
  timeout 15s bash "$R10/.claude/hooks/hook-gate.sh" detect-secrets "$R10/.claude/hooks/detect-secrets.sh" \
    >"$R10/old-cli.out" 2>"$R10/old-cli.err" <<<"$(payload old-cli-session)"
old_cli_rc=$?
env PATH="$R10/bin:$TMP/bin:/usr/bin:/bin" HQ_TEST_HQ_ARGS="$R10/hq.args" HQ_TEST_HQ_STDIN="$R10/hq.stdin" HQ_TEST_HQ_ACK="$R10/hq.ack" \
  HQ_TEST_HQ_OLD_ATTEMPT="$R10/old-cli-attempt" HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R10/watchdog.trigger" \
  HQ_HOOK_TIMEOUT_SENTRY=0 \
  timeout 15s bash "$R10/.claude/hooks/hook-gate.sh" detect-secrets "$R10/.claude/hooks/detect-secrets.sh" \
    >"$R10/baseline.out" 2>"$R10/baseline.err" <<<"$(payload old-cli-baseline-session)"
baseline_rc=$?
set -e
[ "$old_cli_rc" -eq 2 ] || fail "older hq changed blocking hook exit: $old_cli_rc"
[ "$baseline_rc" -eq 2 ] || fail "disabled baseline exit changed: $baseline_rc"
cmp -s "$R10/old-cli.out" "$R10/baseline.out" || fail "older hq changed stdout"
cmp -s "$R10/old-cli.err" "$R10/baseline.err" || fail "older hq changed stderr"
mv "$R10/bin/hq" "$R10/bin/not-hq"
make_gate_hook "$R10" 'printf "missing-hq-out"; printf "missing-hq-err" >&2; exit 2'
set +e
env PATH="$R10/bin:$TMP/bin:/usr/bin:/bin" HQ_TEST_HQ_ARGS="$R10/hq.args" HQ_TEST_HQ_STDIN="$R10/hq.stdin" HQ_TEST_HQ_ACK="$R10/hq.ack" \
  HQ_HOOK_TIMEOUT_SENTRY_LEAD_SECONDS=2 \
  timeout 15s bash "$R10/.claude/hooks/hook-gate.sh" detect-secrets "$R10/.claude/hooks/detect-secrets.sh" \
    >"$R10/missing.out" 2>"$R10/missing.err" <<<"$(payload missing-hq-session)"
missing_rc=$?
set -e
[ "$missing_rc" -eq 2 ] || fail "missing hq changed blocking hook exit: $missing_rc"
cmp -s "$R10/missing.out" "$R10/baseline.out" || fail "missing hq changed stdout"
cmp -s "$R10/missing.err" "$R10/baseline.err" || fail "missing hq changed stderr"
[ "$(event_count "$R10")" = "0" ] || fail "missing hq unexpectedly recorded a report"
pass "older and missing hq CLIs are byte-identical to the disabled baseline"

echo "[11] master warning falls back safely without settings.json"
R11="$(make_root master-no-settings)"
mv "$R11/.claude/settings.json" "$R11/.claude/settings.json.unavailable"
mkdir -p "$R11/personal/hooks/PostToolUse"
# shellcheck disable=SC2016 # This is source text for the fixture child script.
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'while [ "$(wc -l < "${HQ_TEST_HQ_ACK:?}")" -lt 1 ]; do sleep 0.02; done' 'printf "fallback child complete"' > "$R11/personal/hooks/PostToolUse/99-my-slow-hook.sh"
chmod +x "$R11/personal/hooks/PostToolUse/99-my-slow-hook.sh"
printf '%s\t%s\t%s\n' master-dispatch "$R11/.claude/hooks/master-hook.sh" absolute > "$R11/watchdog.trigger"
set +e
env PATH="$R11/bin:$PATH" HQ_TEST_HQ_ARGS="$R11/hq.args" HQ_TEST_HQ_STDIN="$R11/hq.stdin" HQ_TEST_HQ_ACK="$R11/hq.ack" \
  HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=2 HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R11/watchdog.trigger" \
  timeout 30s bash "$R11/.claude/hooks/master-hook.sh" PostToolUse >"$R11/out" 2>"$R11/err" <<<"$(jq -cn --arg session no-settings-session '{hook_event_name: "PostToolUse", tool_name: "Bash", session_id: $session}')"
no_settings_rc=$?
set -e
[ "$no_settings_rc" -eq 0 ] || fail "master without settings.json did not reach reporter acknowledgement: $no_settings_rc"
[ "$(event_count "$R11")" = "2" ] || fail "master without settings.json did not emit warning and late finish"
[ "$(cat "$R11/out")" = 'fallback child complete' ] || fail "master without settings.json changed stdout"
[ ! -s "$R11/err" ] || fail "master without settings.json changed stderr"
fallback_breadcrumb="$(find "$R11/workspace/.hook-timeout-breadcrumbs" -name '*.json' -type f | head -n 1)"
[ -n "$fallback_breadcrumb" ] || fail "master without settings.json did not write a breadcrumb"
jq -e --arg hook_path "$R11/.claude/hooks/master-hook.sh" '
  .metadata.hook_path == $hook_path
  and .metadata.hook_name == "master-hook.sh"
  and .metadata.hook_event == "PostToolUse"
  and .metadata.declared_timeout_ms == 30000
  and .metadata.watchdog_timeout_ms == 2000
' < <(sed '/^---EVENT---$/,$d' "$R11/hq.stdin") >/dev/null \
  || fail "missing settings.json did not use the documented timeout fallback"
pass "master watchdog uses the 30-second fallback without settings.json"

echo "[12] Codex gate warnings use the active Codex registration deadline"
R12_CODEX="$(make_root codex-timeout)"
# Make the Claude registration deliberately different. A Codex fire must read
# .codex/config.toml's 30s PreToolUse registration instead of this 300s value.
set_timeout "$R12_CODEX" 'hook-gate.sh" detect-secrets ' 300
make_gate_hook "$R12_CODEX" "$gate_trigger_and_wait"
run_gate "$R12_CODEX" codex-timeout-session "$R12_CODEX/out" "$R12_CODEX/err" HQ_HARNESS=codex
[ "$(event_count "$R12_CODEX")" = "1" ] || fail "Codex gate fixture did not report exactly one warning"
jq -e '
  .metadata.declared_timeout_ms == 30000
  and .metadata.watchdog_timeout_ms == 28000
' < <(sed '/^---EVENT---$/,$d' "$R12_CODEX/hq.stdin") >/dev/null \
  || fail "Codex gate warning did not use .codex/config.toml's timeout"
pass "Codex gate watchdog reads its active harness registration"

echo "[13] Grok master-child warnings use the active Grok bridge deadline"
R13_GROK="$(make_root grok-timeout)"
grok_child_path="$R13_GROK/personal/hooks/PostToolUse/99-grok-child.sh"
mkdir -p "$(dirname "$grok_child_path")"
: > "$grok_child_path"
printf '%s\t%s\t%s\n' master-child "$grok_child_path" relative > "$R13_GROK/watchdog.trigger"
env PATH="$R13_GROK/bin:$PATH" HQ_TEST_HQ_ARGS="$R13_GROK/hq.args" HQ_TEST_HQ_STDIN="$R13_GROK/hq.stdin" HQ_TEST_HQ_ACK="$R13_GROK/hq.ack" \
  HQ_HARNESS=grok HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R13_GROK/watchdog.trigger" \
  timeout 15s bash "$R13_GROK/.claude/hooks/hook-timeout-watchdog.sh" \
    --root "$R13_GROK" --source master-child --hook-path "$grok_child_path" \
    --event PostToolUse --threshold relative --started-at 0 \
    <<<"$(payload_for_event PostToolUse grok-timeout-session)" \
    >"$R13_GROK/out" 2>"$R13_GROK/err"
[ "$(event_count "$R13_GROK")" = "1" ] || fail "Grok master-child fixture did not report exactly one warning"
jq -e '
  .metadata.declared_timeout_ms == 120000
  and .metadata.watchdog_timeout_ms == 118000
' < <(sed '/^---EVENT---$/,$d' "$R13_GROK/hq.stdin") >/dev/null \
  || fail "Grok master-child warning did not use .grok/hooks/hq-grok-user-bridge.json's timeout"
pass "Grok master-child watchdog reads its active harness registration"

echo "[14] timeout warning fingerprints identify hooks independently of the install root"
R14_A="$(make_root fingerprint-a)"
R14_B="$(make_root fingerprint-b)"
relative_hook_path=".claude/hooks/identity-hook.sh"
hook_a="$R14_A/./$relative_hook_path"
hook_b="$R14_B/$relative_hook_path"

# Exercise both a trailing slash on --root and a leading ./ in the relative
# portion of the hook path. These spellings still identify the same hook.
run_watchdog_for_fingerprint "$R14_A" "$hook_a" PreToolUse same-hook-a "$R14_A/"
run_watchdog_for_fingerprint "$R14_B" "$hook_b" PreToolUse same-hook-b "$R14_B"
run_watchdog_for_fingerprint "$R14_A" "$R14_A/.claude/hooks/other-hook.sh" PreToolUse different-hook "$R14_A/"
run_watchdog_for_fingerprint "$R14_A" "$hook_a" PostToolUse different-event "$R14_A/"

outside_hook_path="$TMP/outside-install/.claude/hooks/outside-hook.sh"
run_watchdog_for_fingerprint "$R14_A" "$outside_hook_path" PreToolUse outside-root "$R14_A/"

symlinked_root_fingerprint=""
if [ "$(hook_timeout_os_name "$(uname -s 2>/dev/null || true)")" != windows ]; then
  R14_SYMLINK="$(make_root fingerprint-symlink)"
  R14_SYMLINK_ALIAS="$TMP/fingerprint-symlink-alias"
  ln -s "$R14_SYMLINK" "$R14_SYMLINK_ALIAS" || fail 'could not create fingerprint symlink fixture'
  resolved_symlink_root="$(cd "$R14_SYMLINK_ALIAS" && pwd -P)"
  [ "$resolved_symlink_root" != "$R14_SYMLINK_ALIAS" ] \
    || fail 'fingerprint symlink fixture did not create distinct path spellings'
  symlink_hook_path="$R14_SYMLINK_ALIAS/.claude/hooks/identity-hook.sh"
  run_watchdog_for_fingerprint "$R14_SYMLINK" "$symlink_hook_path" PreToolUse symlink-root "$R14_SYMLINK"
  symlinked_root_fingerprint="$(fingerprint_from_report "$R14_SYMLINK/symlink-root.hq.stdin")"
fi

same_hook_a_fingerprint="$(fingerprint_from_report "$R14_A/same-hook-a.hq.stdin")"
same_hook_b_fingerprint="$(fingerprint_from_report "$R14_B/same-hook-b.hq.stdin")"
different_hook_fingerprint="$(fingerprint_from_report "$R14_A/different-hook.hq.stdin")"
different_event_fingerprint="$(fingerprint_from_report "$R14_A/different-event.hq.stdin")"
outside_root_fingerprint="$(fingerprint_from_report "$R14_A/outside-root.hq.stdin")"
expected_relative_fingerprint="hook-timeout:PreToolUse:$(sha256_fields "$relative_hook_path")"
expected_outside_fingerprint="hook-timeout:PreToolUse:$(sha256_fields "outside-hook.sh")"

[ "$same_hook_a_fingerprint" = "$same_hook_b_fingerprint" ] \
  || fail "the same hook under two install roots produced different fingerprints: A=$same_hook_a_fingerprint B=$same_hook_b_fingerprint"
[ "$same_hook_a_fingerprint" = "$expected_relative_fingerprint" ] \
  || fail "a hook under the root did not fingerprint from its relative path"
[ "$same_hook_a_fingerprint" != "$different_hook_fingerprint" ] \
  || fail "different hooks under one root shared a fingerprint"
[ "$same_hook_a_fingerprint" != "$different_event_fingerprint" ] \
  || fail "one hook on different events shared a fingerprint"
[ "$outside_root_fingerprint" = "$expected_outside_fingerprint" ] \
  || fail "a hook outside the root did not fingerprint from its basename"
[ -z "$symlinked_root_fingerprint" ] || [ "$symlinked_root_fingerprint" = "$expected_relative_fingerprint" ] \
  || fail "a symlinked temp-root spelling did not fingerprint from its relative hook path"
case "$outside_root_fingerprint" in
  *"$outside_hook_path"*) fail "outside-root fingerprint embedded the absolute hook path" ;;
esac
pass "fingerprints are stable across install roots and remain condition-specific"

echo "[15] threshold metadata records shell, environment, cwd, and running state"
R15_META="$(make_root metadata-fields)"
touch "$R15_META/bash-env"

run_watchdog_metadata_case() {
  local root="$1" label="$2" env_mode="$3"
  local hook_path="$root/.claude/hooks/$label-hook.sh"
  local report="$root/$label.hq.stdin"
  printf '%s\t%s\t%s\n' master-child "$hook_path" relative > "$root/watchdog.trigger"
  if [ "$env_mode" = set ]; then
    env \
      BASH_ENV="$root/bash-env" \
      SHELL='C:\Program Files\Git\bin\zsh.EXE' \
      PATH="$root/bin:$PATH" \
      HQ_TEST_HQ_ARGS="$root/$label.hq.args" \
      HQ_TEST_HQ_STDIN="$report" \
      HQ_TEST_HQ_ACK="$root/$label.hq.ack" \
      HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
      HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$root/watchdog.trigger" \
      timeout 15s bash "$root/.claude/hooks/hook-timeout-watchdog.sh" \
        --root "$root" --source master-child --hook-path "$hook_path" \
        --event PreToolUse --threshold relative --started-at 0 \
        >"$root/$label.out" 2>"$root/$label.err" \
        <<<"$(payload_for_event_with_cwd PreToolUse "$label-session" "$root")"
  else
    env \
      -u BASH_ENV \
      PATH="$root/bin:$PATH" \
      HQ_TEST_HQ_ARGS="$root/$label.hq.args" \
      HQ_TEST_HQ_STDIN="$report" \
      HQ_TEST_HQ_ACK="$root/$label.hq.ack" \
      HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=2 \
      HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$root/watchdog.trigger" \
      timeout 15s bash "$root/.claude/hooks/hook-timeout-watchdog.sh" \
        --root "$root" --source master-child --hook-path "$hook_path" \
        --event PreToolUse --threshold relative --started-at 0 \
        >"$root/$label.out" 2>"$root/$label.err" \
        <<<"$(payload_for_event_with_cwd PreToolUse "$label-session" "$root")"
  fi
  [ "$(grep -c '^---EVENT---$' "$report" || true)" -ge 1 ] || fail "$label metadata case did not report"
  [ ! -s "$root/$label.err" ] || fail "$label metadata case wrote to stderr"
}

run_watchdog_metadata_case "$R15_META" metadata-set set
run_watchdog_metadata_case "$R15_META" metadata-unset unset
if ! jq -e '
  .type == "hook_timeout_warning"
  and .metadata.bash_env_set == "set"
  and (.metadata.shell | startswith("bash "))
  and (.metadata.timing_precision == "ms" or .metadata.timing_precision == "s")
  and .metadata.cwd_kind == "hq-root"
  and (.metadata.nproc | type == "number" and . >= 1)
  and .metadata.hook_script == "metadata-set-hook.sh"
  and .metadata.exit_code == "running"
  and (.metadata.hook_sequence | type == "array" and length <= 20)
' < <(sed '/^---EVENT---$/,$d' "$R15_META/metadata-set.hq.stdin") >/dev/null; then
  jq -c '{type, metadata: (.metadata | {bash_env_set, shell, cwd_kind, nproc, hook_script, exit_code, hook_sequence})}' \
    < <(sed '/^---EVENT---$/,$d' "$R15_META/metadata-set.hq.stdin") >&2 || true
  fail "BASH_ENV=set metadata was incomplete or unsafe"
fi
jq -e '
  .type == "hook_timeout_warning"
  and .metadata.bash_env_set == "unset"
  and (.metadata.timing_precision == "ms" or .metadata.timing_precision == "s")
  and .metadata.cwd_kind == "hq-root"
  and .metadata.hook_script == "metadata-unset-hook.sh"
  and .metadata.exit_code == "running"
' < <(sed '/^---EVENT---$/,$d' "$R15_META/metadata-unset.hq.stdin") >/dev/null \
  || fail "BASH_ENV=unset metadata was incomplete or unsafe"
pass "threshold metadata exposes bounded runtime context without payload values"

echo "[16] late finish reporting includes a bounded hook journal"
R16="$(make_root late-finish)"
set_timeout "$R16" 'master-hook.sh" PreToolUse' 4
mkdir -p "$R16/core/hooks/PreToolUse"
for index in $(seq -w 1 25); do
  printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'exit 0' \
    > "$R16/core/hooks/PreToolUse/${index}-journal-fast.sh"
  chmod +x "$R16/core/hooks/PreToolUse/${index}-journal-fast.sh"
done
late_master_path="$R16/.claude/hooks/master-hook.sh"
# Normal child dispatch must append to the hook-history journal without taking
# the warning compaction path for every child. Phase timings use a separate
# per-invocation .debug.tsv file, and the Windows spawn probe can re-create the
# journal directory, so exclude those instrumentation paths and count only
# hook-history compaction churn.
system_mkdir="$(command -v mkdir)"
system_tail="$(command -v tail)"
system_mv="$(command -v mv)"
: > "$R16/journal-fs-ops"
printf '%s\n' '#!/usr/bin/env bash' \
  'case " $* " in *hook-timeout-journal*) case " $* " in *".debug.tsv"*|*"/.hook-timeout-journal "*) ;; *) printf "%s\n" mkdir >> "${HQ_TEST_JOURNAL_FS_OPS:?}" ;; esac ;; esac' \
  "exec \"$system_mkdir\" \"\$@\"" > "$R16/bin/mkdir"
printf '%s\n' '#!/usr/bin/env bash' \
  'case " $* " in *hook-timeout-journal*) case " $* " in *".debug.tsv"*|*"/.hook-timeout-journal "*) ;; *) printf "%s\n" tail >> "${HQ_TEST_JOURNAL_FS_OPS:?}" ;; esac ;; esac' \
  "exec \"$system_tail\" \"\$@\"" > "$R16/bin/tail"
printf '%s\n' '#!/usr/bin/env bash' \
  'case " $* " in *hook-timeout-journal*) case " $* " in *".debug.tsv"*|*"/.hook-timeout-journal "*) ;; *) printf "%s\n" mv >> "${HQ_TEST_JOURNAL_FS_OPS:?}" ;; esac ;; esac' \
  "exec \"$system_mv\" \"\$@\"" > "$R16/bin/mv"
chmod +x "$R16/bin/mkdir" "$R16/bin/tail" "$R16/bin/mv"
# shellcheck disable=SC2016 # These quoted lines are source text for the fixture child.
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'cat >/dev/null' \
  'printf "%s\t%s\t%s\n" master-dispatch "$HQ_TEST_MASTER_PATH" absolute > "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"' \
  'printf "%s\t%s\t%s\n" master-dispatch "$HQ_TEST_MASTER_PATH" relative >> "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"' \
  'while [ "$(wc -l < "${HQ_TEST_HQ_ACK:?}")" -lt 2 ]; do sleep 0.02; done' \
  'printf "late stdout"' \
  'exit 7' > "$R16/core/hooks/PreToolUse/99-late-finish.sh"
chmod +x "$R16/core/hooks/PreToolUse/99-late-finish.sh"
# Windows logs measured 48.8 seconds for the deliberate 25-hook journal
# fixture, so keep a 60-second bound with measured headroom.
set +e
env \
  BASH_ENV= \
  PATH="$R16/bin:$PATH" \
  HQ_TEST_HQ_ARGS="$R16/hq.args" \
  HQ_TEST_HQ_STDIN="$R16/hq.stdin" \
  HQ_TEST_HQ_ACK="$R16/hq.ack" \
  HQ_TEST_JOURNAL_FS_OPS="$R16/journal-fs-ops" \
  HQ_TEST_MASTER_PATH="$late_master_path" \
  HQ_HARNESS=codex \
  SHELL=/bin/zsh \
  HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 \
  HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=1 \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R16/watchdog.trigger" \
  timeout 60s bash "$R16/.claude/hooks/master-hook.sh" PreToolUse \
  >"$R16/out" 2>"$R16/err" <<<"$(payload_for_event PreToolUse late-finish-session)"
late_finish_rc=$?
set -e
[ "$late_finish_rc" -eq 7 ] || fail "late-finish fixture changed its child exit code: $late_finish_rc"
[ "$(event_count "$R16")" = "3" ] || fail "late-finish fixture should emit two warnings and one completion event"
jq -s -e --arg hook_path "$late_master_path" '
  length == 3
  and ([.[] | select(.type == "hook_timeout_warning")] | length == 2)
  and ([.[] | select(.type == "hook_late_finish")] | length == 1)
  and (all(.[]; .metadata.hook_path == $hook_path))
  and (all(.[]; .metadata.hook_script == "master-hook.sh"))
  and (all(.[]; (.metadata.hook_sequence | type == "array" and length <= 20)))
  and (all(.[]; all(.metadata.hook_sequence[];
    (.script | test("^[A-Za-z0-9._-]{1,48}$"))
    and (.event | type == "string" and length > 0 and length <= 48)
    and (.ms | type == "number" and . >= 0 and floor == .))))
  and (all(.[]; .metadata.declared_timeout_ms == 30000))
  and ([.[] | .metadata.watchdog_timeout_ms] | sort == [1000, 1000, 29000])
  and (all(.[]; (.metadata.shell | startswith("bash "))))
  and (all(.[]; (.metadata.timing_precision == "ms" or .metadata.timing_precision == "s")))
  and ([.[] | .fingerprint] | unique | length == 1)
  and ([.[] | select(.type == "hook_late_finish") | .metadata.final_elapsed_ms]
       | all(type == "number" and . >= 0))
  and ([.[] | select(.type == "hook_late_finish") | .metadata.exit_code] == [7])
' < <(sed '/^---EVENT---$/d' "$R16/hq.stdin") >/dev/null \
  || fail "late-finish event or bounded journal metadata was incomplete"
[ ! -s "$R16/err" ] || fail "late-finish instrumentation changed master stderr"
late_journal_hash="$(sha256_fields late-finish-session)"
late_journal_meta="$R16/workspace/.hook-timeout-journal/$late_journal_hash.tsv.meta"
grep -Fxq 'bash_env_set=set' "$late_journal_meta" \
  || fail "master journal did not record its BASH_ENV state"
grep -Eq '^timing_precision=(ms|s)$' "$late_journal_meta" \
  || fail "master journal did not record timing precision"
journal_fs_ops_count="$(wc -l < "$R16/journal-fs-ops")"
[ "$journal_fs_ops_count" -le 10 ] \
  || fail "normal dispatch performed per-child journal filesystem churn: $journal_fs_ops_count operations"
late_journal_file="${late_journal_meta%.meta}"
journal_line_count="$(wc -l < "$late_journal_file" 2>/dev/null || printf '0')"
[ "$journal_line_count" -le 40 ] || fail "completed hook history exceeded its 40-row bound: $journal_line_count rows"
if awk -F '\t' 'NF == 5 && $3 == "running" { found = 1 } END { exit(found ? 0 : 1) }' "$late_journal_file"; then
  fail "completed hook history retained per-child running records"
fi
pass "late finish is emitted once with final duration, exit code, and the top-three slowest hooks"

dispatch_timestamp_reads="$(awk '
  index($0, "child_started_ms=\"$MASTER_NOW_MS\"") { count++ }
  index($0, "child_ended_ms=\"$MASTER_NOW_MS\"") { count++ }
  END { print count + 0 }
' "$ROOT/core/scripts/tests/fixtures/us027-retired/.claude/hooks/master-hook.sh")"
[ "$dispatch_timestamp_reads" -eq 4 ] \
  || fail "exceeded child path must use all four parent-shell dispatch timestamps (found $dispatch_timestamp_reads)"
pass "exceeded timeout path uses parent-shell dispatch timestamps"

echo "[17b] a child that returns 124 is not misclassified as a timeout"
R17_STATUS="$(make_root child-status-124)"
mkdir -p "$R17_STATUS/core/hooks/PreToolUse"
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' 'exit 124' \
  > "$R17_STATUS/core/hooks/PreToolUse/10-status-124-child.sh"
chmod +x "$R17_STATUS/core/hooks/PreToolUse/10-status-124-child.sh"
set +e
env \
  BASH_ENV= \
  PATH="$R17_STATUS/bin:$PATH" \
  HQ_TEST_HQ_ARGS="$R17_STATUS/hq.args" \
  HQ_TEST_HQ_STDIN="$R17_STATUS/hq.stdin" \
  HQ_TEST_HQ_ACK="$R17_STATUS/hq.ack" \
  HQ_HOOK_TIMEOUT_SENTRY=0 \
  HQ_MASTER_CHILD_TIMEOUT=1 \
  HQ_MASTER_BLOCKING_CHILD_TIMEOUT=1 \
  timeout 15s bash "$R17_STATUS/.claude/hooks/master-hook.sh" PreToolUse \
  >"$R17_STATUS/out" 2>"$R17_STATUS/err" <<<"$(payload_for_event PreToolUse child-status-124-session)"
status_124_rc=$?
set -e
[ "$status_124_rc" -eq 124 ] || fail "legitimate child status 124 was changed: $status_124_rc"
[ "$(event_count "$R17_STATUS")" = "0" ] || fail "legitimate child status 124 was reported as a timeout"
[ ! -s "$R17_STATUS/err" ] || fail "legitimate child status 124 changed master stderr"
pass "out-of-band completion marker distinguishes status 124 from a timeout"

echo "[18] warning compaction recovers an abandoned journal lock"
R18_LOCK="$(make_root stale-journal-lock)"
set_timeout "$R18_LOCK" 'master-hook.sh" PreToolUse' 4
mkdir -p "$R18_LOCK/core/hooks/PreToolUse"
stale_lock_session="stale-journal-lock-session"
stale_lock_hash="$(sha256_fields "$stale_lock_session")"
stale_lock_journal_dir="$R18_LOCK/workspace/.hook-timeout-journal"
stale_lock_journal="$stale_lock_journal_dir/$stale_lock_hash.tsv"
mkdir -p "$stale_lock_journal_dir"
for index in $(seq -w 1 50); do
  printf 'pre-%s\tPreToolUse\t1\n' "$index"
done > "$stale_lock_journal"
mkdir "$stale_lock_journal.lock"
printf '999999999\n' > "$stale_lock_journal.lock/pid"
stale_lock_child="$R18_LOCK/core/hooks/PreToolUse/10-stale-lock-child.sh"
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' \
  'printf "%s\\t%s\\t%s\\n" master-dispatch "${HQ_TEST_MASTER_PATH:?}" absolute > "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"' \
  'printf "%s\\t%s\\t%s\\n" master-dispatch "${HQ_TEST_MASTER_PATH:?}" relative >> "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"' \
  'while [ "$(wc -l < "${HQ_TEST_HQ_ACK:?}")" -lt 2 ]; do sleep 0.02; done' \
  > "$stale_lock_child"
chmod +x "$stale_lock_child"
set +e
env \
  PATH="$R18_LOCK/bin:$PATH" \
  HQ_TEST_HQ_ARGS="$R18_LOCK/hq.args" \
  HQ_TEST_HQ_STDIN="$R18_LOCK/hq.stdin" \
  HQ_TEST_HQ_ACK="$R18_LOCK/hq.ack" \
  HQ_TEST_MASTER_PATH="$R18_LOCK/.claude/hooks/master-hook.sh" \
  HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 \
  HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=1 \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R18_LOCK/watchdog.trigger" \
  timeout "$(fixture_master_timeout_seconds)s" bash "$R18_LOCK/.claude/hooks/master-hook.sh" PreToolUse \
  >"$R18_LOCK/out" 2>"$R18_LOCK/err" <<<"$(payload_for_event PreToolUse "$stale_lock_session")"
stale_lock_rc=$?
set -e
[ "$stale_lock_rc" -eq 0 ] || fail "stale journal lock fixture changed master exit: $stale_lock_rc"
[ "$(event_count "$R18_LOCK")" = "3" ] || fail "stale journal lock fixture did not emit both warnings and late finish"
[ ! -e "$stale_lock_journal.lock" ] || fail "stale journal lock was not reclaimed"
jq -s -e --arg child "$(basename "$stale_lock_child")" '
  length == 3
  and any(.[]; any(.metadata.hook_sequence[]; .script == $child))
' < <(sed '/^---EVENT---$/d' "$R18_LOCK/hq.stdin") >/dev/null \
  || fail "stale journal lock prevented compaction from preserving the current child"
[ ! -s "$R18_LOCK/err" ] || fail "stale journal lock recovery changed master stderr"
pass "stale journal lock recovery preserves the bounded hook sequence"

echo "[19] warning reporting completes before the watchdog group is stopped"
R19_REPORT="$(make_root reporter-completion)"
set_timeout "$R19_REPORT" 'master-hook.sh" PreToolUse' 4
mkdir -p "$R19_REPORT/core/hooks/PreToolUse"
cat > "$R19_REPORT/bin/hq" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "--version" ]; then
  printf '5.183.0\n'
  exit 0
fi
trap 'printf "killed\\n" >> "${HQ_TEST_HQ_KILLED_FILE:?}"; exit 143' TERM
printf '%s\n' "${HQ_NO_UPDATE_CHECK:-unset}" >> "${HQ_TEST_HQ_UPDATE_CHECK:?}"
printf '%s\n' "$*" >> "${HQ_TEST_HQ_ARGS:?}"
event_json="$(cat)"
printf '%s' "$event_json" >> "${HQ_TEST_HQ_STDIN:?}"
printf 'reported\n' >> "${HQ_TEST_HQ_ACK:?}"
case "$event_json" in
  *'"type":"hook_timeout_warning"'*)
  : > "${HQ_TEST_HQ_ENTERED_FILE:?}"
  while [ ! -e "${HQ_TEST_HQ_RELEASE_FILE:?}" ]; do sleep 0.02; done
  ;;
esac
printf '\n---EVENT---\n' >> "${HQ_TEST_HQ_STDIN:?}"
EOF
chmod +x "$R19_REPORT/bin/hq"
reporter_child="$R19_REPORT/core/hooks/PreToolUse/10-reporter-completion-child.sh"
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' \
  'printf "%s\\t%s\\t%s\\n" master-dispatch "${HQ_TEST_MASTER_PATH:?}" absolute > "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"' \
  'printf "%s\\t%s\\t%s\\n" master-dispatch "${HQ_TEST_MASTER_PATH:?}" relative >> "${HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE:?}"' \
  'while [ "$(wc -l < "${HQ_TEST_HQ_ACK:?}")" -lt 2 ]; do sleep 0.02; done' \
  > "$reporter_child"
chmod +x "$reporter_child"
: > "$R19_REPORT/reporter-entered"
: > "$R19_REPORT/reporter-killed"
env \
  PATH="$R19_REPORT/bin:$PATH" \
  HQ_TEST_HQ_ARGS="$R19_REPORT/hq.args" \
  HQ_TEST_HQ_STDIN="$R19_REPORT/hq.stdin" \
  HQ_TEST_HQ_ACK="$R19_REPORT/hq.ack" \
  HQ_TEST_HQ_RELEASE_FILE="$R19_REPORT/release-reporters" \
  HQ_TEST_HQ_ENTERED_FILE="$R19_REPORT/reporter-entered" \
  HQ_TEST_HQ_KILLED_FILE="$R19_REPORT/reporter-killed" \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_WAIT_FILE="$R19_REPORT/wait-entered" \
  HQ_TEST_MASTER_PATH="$R19_REPORT/.claude/hooks/master-hook.sh" \
  HQ_HOOK_TIMEOUT_MASTER_ABSOLUTE_SECONDS=1 \
  HQ_HOOK_TIMEOUT_MASTER_WARN_LEAD_SECONDS=1 \
  HQ_HOOK_TIMEOUT_SENTRY_TEST_TRIGGER_FILE="$R19_REPORT/watchdog.trigger" \
  bash "$R19_REPORT/.claude/hooks/master-hook.sh" PreToolUse \
  >"$R19_REPORT/out" 2>"$R19_REPORT/err" <<<"$(payload_for_event PreToolUse reporter-completion-session)" &
reporter_master_pid=$!
for _ in $(seq 1 750); do
  [ -e "$R19_REPORT/reporter-entered" ] && break
  sleep 0.02
done
[ -e "$R19_REPORT/reporter-entered" ] || fail "reporter completion fixture did not block warning delivery"
for _ in $(seq 1 750); do
  [ -e "$R19_REPORT/wait-entered" ] && break
  sleep 0.02
done
[ -e "$R19_REPORT/wait-entered" ] || fail "master did not enter the reporter completion wait"
sleep 0.5
if kill -0 "$reporter_master_pid" >/dev/null 2>&1; then
  : > "$R19_REPORT/master-waited"
fi
sleep 0.25
: > "$R19_REPORT/release-reporters"
set +e
wait "$reporter_master_pid"
reporter_completion_rc=$?
set -e
[ "$reporter_completion_rc" -eq 0 ] || fail "reporter completion fixture changed master exit: $reporter_completion_rc"
[ -e "$R19_REPORT/master-waited" ] || fail "master stopped before warning reporters completed"
[ ! -s "$R19_REPORT/reporter-killed" ] || fail "warning reporter was killed before it completed"
[ "$(event_count "$R19_REPORT")" = "3" ] || fail "master stopped the warning reporters before they completed"
[ ! -s "$R19_REPORT/err" ] || fail "reporter completion wait changed master stderr"
pass "warning reporters finish before their process group is stopped"

echo "[20] every timeout reporter disables hq self-update"
[ -s "$HQ_TEST_HQ_UPDATE_CHECK" ] || fail "no hq timeout reporter invocation was recorded"
if grep -qv '^1$' "$HQ_TEST_HQ_UPDATE_CHECK"; then
  fail "a timeout reporter invoked hq without HQ_NO_UPDATE_CHECK=1"
fi
pass "every timeout reporter sets HQ_NO_UPDATE_CHECK=1"

echo "[21] debug-context names are bounded, scrubbed, version-gated, and capped"
probe_assert_eq 'known child basename drops path and arguments' 'check-hq-update.sh' \
  "$(hook_timeout_normalize_basename "$TMP/home User/.claude/hooks/check-hq-update.sh --token /home/alice/secret")"
probe_assert_eq 'Python child name is classified without invoking Python' 'python3.exe' \
  "$(hook_timeout_normalize_basename "$TMP/bin/python3.exe --version")"
probe_assert_eq 'unknown child basename normalizes to other' 'other' \
  "$(hook_timeout_normalize_basename "$TMP/bin/unlisted-runner --password hidden")"
probe_assert_eq 'unknown phase normalizes to other' 'other' \
  "$(hook_timeout_normalize_phase 'secret-phase-name')"

phase_file="$TMP/phase-timings.tsv"
: > "$phase_file"
for phase_index in $(seq 1 26); do
  printf 'external_command\t%s\n' "$phase_index" >> "$phase_file"
done
phase_timings="$(hook_timeout_phase_timings_json "$phase_file" "$TMP/no-active-phase")"
[ "$(jq 'length' <<<"$phase_timings")" -eq 24 ] || fail "phase timing list was not capped at 24"
debug_context="$(hook_timeout_debug_context_json \
  "$TMP/home User/.claude/hooks/check-hq-update.sh --private /home/alice" \
  'UnknownEvent' 30000 15000 15000 "$phase_timings" 'unknown-wait' \
  "$TMP/home User/bin/unlisted-runner --password hidden" 1200 1.25 unavailable unavailable)"
jq -e '
  (keys | sort) == ["budget_ms", "elapsed_ms", "hook_event", "hook_name", "load_average", "phase_timings", "process_count", "remaining_ms", "spawn_ms", "wait_point", "waiting_child_basename", "waiting_child_elapsed_ms"]
  and .hook_name == "check-hq-update.sh"
  and .hook_event == "other"
  and .wait_point == "other"
  and .waiting_child_basename == "other"
  and (.phase_timings | length == 24)
' <<<"$debug_context" >/dev/null || fail "debug context was not normalized to the accepted fields"
if grep -Eq '(/home/|home User|--private|--password|hidden|alice|secret)' <<<"$debug_context"; then
  fail "debug context leaked a path, home directory, or argument"
fi
base_report="$(jq -cn --arg hook_path "$TMP/repos/private/hq-core-staging/.claude/hooks/master-hook.sh" \
  --arg session_id 'session-test-abc123' --arg event 'PreToolUse' \
  '{type:"hook_timeout_warning",message:"HQ hook is approaching configured timeout",fingerprint:"hook-timeout:PreToolUse:abc",level:"warning",metadata:{hook_name:"master-hook.sh",hook_path:$hook_path,hook_event:$event,session_id:$session_id,hook_sequence:[{script:"check-hq-update.sh",event:"PreToolUse",ms:10}]}}')"
bounded_report="$(hook_timeout_attach_debug_context "$base_report" "$debug_context")"
[ "$(printf '%s' "$bounded_report" | wc -c | tr -d '[:space:]')" -le 2048 ] \
  || fail "24-phase hook timeout report exceeded the 2,048-byte CLI limit"
jq -e '.metadata.hook_timeout_debug_context.phase_timings | length <= 24' \
  <<<"$bounded_report" >/dev/null || fail "payload bound dropped phase limit"
# Trimming for the byte limit drops older repeats of a phase first, so the
# one-off early phases and the latest child sample stay in the report.
early_phase_timings="$(jq -cn '
  [{phase: "startup", elapsed_ms: 11}, {phase: "source", elapsed_ms: 12},
   {phase: "config_load", elapsed_ms: 13}, {phase: "policy_load", elapsed_ms: 14}]
  + [range(1; 21) | {phase: "external_command", elapsed_ms: (100000 + .)}]')"
early_debug_context="$(hook_timeout_debug_context_json master-hook.sh PreToolUse 4000 3600 400 \
  "$early_phase_timings" external_command check-hq-update.sh 2100 unavailable 16 2)"
early_base_report="$(jq -c '.metadata.hook_sequence += [range(1; 9)
  | {script: "registry-guard-\(.).sh", event: "PreToolUse", ms: 10}]' <<<"$base_report")"
early_bounded_report="$(hook_timeout_attach_debug_context "$early_base_report" "$early_debug_context")"
[ "$(printf '%s' "$early_bounded_report" | wc -c | tr -d '[:space:]')" -le 2048 ] \
  || fail "early-phase hook timeout report exceeded the 2,048-byte CLI limit"
jq -e '
  .metadata.hook_timeout_debug_context.phase_timings as $kept
  | ($kept | length) < 24
    and ($kept[:4] | map(.phase)) == ["startup", "source", "config_load", "policy_load"]
    and $kept[-1] == {phase: "external_command", elapsed_ms: 100020}
    and ([$kept[] | select(.phase == "external_command") | .elapsed_ms]
      | . == sort and length >= 1)
' <<<"$early_bounded_report" >/dev/null || {
  jq -c '.metadata.hook_timeout_debug_context.phase_timings' <<<"$early_bounded_report" >&2 || true
  fail "byte bound dropped early phases before repeated child samples"
}

old_cli="$TMP/bin/hq-old-version"
new_cli="$TMP/bin/hq-new-version"
printf '%s\n' '#!/usr/bin/env bash' '[ "${HQ_NO_UPDATE_CHECK:-}" = 1 ] || exit 90' 'printf 5.182.0' > "$old_cli"
printf '%s\n' '#!/usr/bin/env bash' '[ "${HQ_NO_UPDATE_CHECK:-}" = 1 ] || exit 90' 'printf 5.183.0' > "$new_cli"
prefixed_hq_cli="$TMP/bin/hq-prefixed-version"
prefixed_cli_cli="$TMP/bin/cli-prefixed-version"
printf '%s\n' '#!/usr/bin/env bash' '[ "${HQ_NO_UPDATE_CHECK:-}" = 1 ] || exit 90' 'echo "hq 5.200.0"' > "$prefixed_hq_cli"
printf '%s\n' '#!/usr/bin/env bash' '[ "${HQ_NO_UPDATE_CHECK:-}" = 1 ] || exit 90' 'echo "CLI 5.183.0"' > "$prefixed_cli_cli"
chmod +x "$old_cli" "$new_cli" "$prefixed_hq_cli" "$prefixed_cli_cli"
hook_timeout_cli_supports_debug_context "$old_cli" "$TMP/old-cli-version" Linux \
  && fail "pre-#801 hq-cli version was allowed to receive nested metadata"
hook_timeout_cli_supports_debug_context "$new_cli" "$TMP/new-cli-version" Linux \
  || fail "hq-cli 5.183.0 receiver version was not allowed"
hook_timeout_cli_supports_debug_context "$prefixed_hq_cli" "$TMP/prefixed-hq-version" Linux \
  || fail "prefixed hq version output was not parsed"
[ "$(cat "$TMP/prefixed-hq-version")" = "5.200.0" ] \
  || fail "prefixed hq version cache did not store only the semantic version"
hook_timeout_cli_supports_debug_context "$prefixed_cli_cli" "$TMP/prefixed-cli-version" Linux \
  || fail "prefixed CLI version output was not parsed"
[ "$(cat "$TMP/prefixed-cli-version")" = "5.183.0" ] \
  || fail "prefixed CLI version cache did not store only the semantic version"
printf '%s\n' 'hq 5.200.0' > "$TMP/prefixed-cache-hit-version"
hook_timeout_cli_supports_debug_context "$TMP/bin/must-not-run" "$TMP/prefixed-cache-hit-version" Linux \
  || fail "prefixed cached CLI version output was not parsed"
pass "nested metadata is version-gated and every report stays within the receiver limit"

echo "[22] master debug phase markers do not fork and persist one bounded snapshot"
phase_trace="$TMP/master-debug-phase.trace"
phase_state="$TMP/master-debug-phase.state"
child_phase_state="$TMP/child-debug-phase.state"
child_active_state="$TMP/child-debug-phase.active"
if ! bash -c '
  PS4="+${BASH_SUBSHELL}: "
  set -x
  . "$1"
  MASTER_DEBUG_PHASE_BUFFER=()
  MASTER_DEBUG_PHASE_FILE=""
  MASTER_DEBUG_ACTIVE_PHASE_FILE="$2"
  MASTER_DEBUG_ACTIVE_PHASE=""
  MASTER_DEBUG_ACTIVE_STARTED=""
  master_debug_phase_buffer_record startup 3
  master_debug_phase_buffer_record source 5
  master_debug_phase_start external_command
  master_debug_phase_finish external_command
  HQ_HOOK_TIMEOUT_CHILD_PHASE_FILE="$3"
  HQ_HOOK_TIMEOUT_CHILD_ACTIVE_PHASE_FILE="$4"
  export HQ_HOOK_TIMEOUT_CHILD_PHASE_FILE HQ_HOOK_TIMEOUT_CHILD_ACTIVE_PHASE_FILE
  : > "$3"
  : > "$4"
  if [ -n "${EPOCHREALTIME:-}" ]; then
    hook_timeout_child_phase_start parse
    hook_timeout_child_phase_finish parse
  fi
  set +x
' _ "$PROBE_SRC" "$phase_state" "$child_phase_state" "$child_active_state" 2>"$phase_trace"; then
  fail "debug phase helpers were not callable from the probe library"
fi
if grep -Eq '^\+[1-9]' "$phase_trace"; then
  cat "$phase_trace" >&2
  fail "master_debug_phase_start/finish forked a Bash subshell"
fi
IFS=$'\t' read -r saved_phase _ saved_completed < "$phase_state" || true
[ "$saved_phase" = external_command ] \
  && [ "$saved_completed" = 'startup:3,source:5' ] \
  || fail "active phase snapshot omitted completed timings"
if [ -n "${EPOCHREALTIME:-}" ]; then
  IFS=$'\t' read -r saved_phase saved_elapsed < "$child_phase_state" || true
  [[ "$saved_phase" = parse && "$saved_elapsed" =~ ^[0-9]+$ ]] \
    || fail "child phase helpers did not save an elapsed duration"
  [ ! -s "$child_active_state" ] || fail "child phase finish left a stale active marker"
fi
pass "phase helpers stay in the caller and persist bounded timing state"

echo "[23] Bash 3.2 coarse clock retains the active phase at zero elapsed milliseconds"
coarse_phase_timings="$TMP/coarse-clock-phase-timings.json"
# SECONDS ticks on the wall-clock second, so a boundary can fall between the
# marker and the read. Accept only a sample whose clock did not move across the
# call; that sample is the zero-elapsed case this step asserts.
(
  unset EPOCHREALTIME
  for _ in 1 2 3 4 5; do
    SECONDS=42
    hook_timeout_phase_timings_json "" "" $'external_command\tseconds:42' > "$coarse_phase_timings"
    [ "$SECONDS" -ne 42 ] || exit 0
  done
  exit 1
) || fail "coarse Bash clock never held still across one phase-timing call"
jq -e 'any(.[]; .phase == "external_command" and .elapsed_ms == 0)' \
  "$coarse_phase_timings" >/dev/null \
  || fail "coarse Bash clock dropped the active external-command phase"
pass "coarse Bash clock retains the active phase when elapsed time rounds to zero"

echo "[24] coarse active-phase snapshots use a clock shared with the watchdog"
coarse_epoch_phase_timings="$TMP/coarse-epoch-phase-timings.json"
(
  unset EPOCHREALTIME EPOCHSECONDS
  date() { printf '43\n'; }
  hook_timeout_phase_timings_json "" "" $'parse\tepoch-seconds:42'
) > "$coarse_epoch_phase_timings"
jq -e 'any(.[]; .phase == "parse" and .elapsed_ms == 1000)' "$coarse_epoch_phase_timings" >/dev/null \
  || fail "coarse epoch active phase did not produce a shared-clock duration"
pass "coarse active-phase duration uses a shared epoch-second marker"

echo "ALL PASS: hook-timeout-sentry"
