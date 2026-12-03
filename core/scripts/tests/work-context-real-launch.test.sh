#!/usr/bin/env bash
# hq-core: public
# US-011 acceptance: binding paths for Work Mesh Live trusted context.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
PASS=0
FAIL=0
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
pass() { echo "PASS: $*"; PASS=$((PASS + 1)); }
now_ms() { perl -MTime::HiRes=time -e 'printf "%.0f", time() * 1000'; }

SESSION_START="$REPO_ROOT/core/hooks/SessionStart/35-work-mesh-session-start.sh"
TURN_START="$REPO_ROOT/core/hooks/UserPromptSubmit/35-work-mesh-turn-start.sh"
TURN_END="$REPO_ROOT/core/hooks/Stop/70-work-mesh-turn-end.sh"
BIND="$REPO_ROOT/core/scripts/work-mesh-live-bind-trusted.sh"
REBIND="$REPO_ROOT/core/scripts/work-mesh-live-rebind.sh"
AUTO="$REPO_ROOT/.claude/hooks/auto-session-project.sh"

for f in "$SESSION_START" "$TURN_START" "$TURN_END" "$BIND" "$REBIND" "$AUTO"; do
  [ -f "$f" ] || { echo "FATAL: missing $f" >&2; exit 1; }
done
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq required" >&2; exit 1; }

SANDBOX="$(mktemp -d)"
cleanup() { rm -rf "$SANDBOX" 2>/dev/null || true; }
trap cleanup EXIT

HOME_DIR="$SANDBOX/home"
HQ="$SANDBOX/hq"
mkdir -p "$HOME_DIR" "$HQ/workspace/sessions" "$HQ/core/scripts" "$HQ/core/hooks/SessionStart" "$HQ/companies/acme" "$HQ/companies/otherco" "$HQ/companies/cmp_FIXTURE" \
  "$HQ/.claude/hooks" "$SANDBOX/bin"
cp -R "$REPO_ROOT/core/scripts/lib" "$HQ/core/scripts/lib"
cp "$REPO_ROOT/core/scripts/hq-session.sh" "$HQ/core/scripts/"
cp "$REPO_ROOT/core/scripts/work-mesh-live-bind-trusted.sh" "$HQ/core/scripts/"
cp "$REPO_ROOT/core/scripts/work-mesh-live-rebind.sh" "$HQ/core/scripts/"
cp "$REPO_ROOT/core/scripts/hook-lib.sh" "$HQ/core/scripts/"
cp "$REPO_ROOT/.claude/hooks/auto-session-project.sh" "$HQ/.claude/hooks/"
mkdir -p "$HQ/core/scripts" && cp "$REPO_ROOT/core/scripts/setup-path-flag.cjs" "$HQ/core/scripts/"
chmod +x "$HQ/core/scripts/"*.sh "$HQ/.claude/hooks/"*.sh
# Point hooks at repo (enqueue lives in real tree via HQ_ROOT for hooks)
cat > "$HQ/companies/manifest.yaml" <<'YAML'
companies:
  acme:
    name: Acme
  otherco:
    name: Otherco
  cmp_FIXTURE:
    name: Synthetic cloud company ID
YAML

export HOME="$HOME_DIR"
export WORK_MESH_HOME="$HOME_DIR"
export WORK_MESH_SPOOL="$HOME_DIR/.hq/work-mesh/spool.jsonl"
export WORK_MESH_SEQ_DIR="$HOME_DIR/.hq/work-mesh/seq"
export HQ_WORK_MESH_RECONCILE_STUB=1
export HQ_RECONCILE_PID_FILE="$SANDBOX/reconcile.pids"
export HQ_HQ_SESSION_NO_CLI=1
unset HQ_WORK_MESH_DISABLED HQ_DISABLED_HOOKS || true
# This fixture supplies its own runtime IDs. Do not let the caller's live
# SessionStart environment leak into the test and relabel a synthetic session.
unset HQ_SESSION_ID HQ_PARENT_SESSION_ID HQ_SPAWN_COMPANY HQ_SPAWN_PROJECT HQ_SPAWN_TASK || true

cat > "$SANDBOX/bin/hq" <<'HQ'
#!/usr/bin/env bash
if [ "$1" = "mesh" ] && [ "$2" = "daemon" ] && [ "$3" = "status" ] && [ "$4" = "--json" ]; then
  [ -z "${HQ_DAEMON_STATUS_CALLS:-}" ] || printf 'status\n' >> "$HQ_DAEMON_STATUS_CALLS"
  printf '%s\n' "${HQ_DAEMON_STATUS_JSON:-}"
elif [ "$1" = "mesh" ] && [ "$2" = "context" ] && [ "$3" = "default" ] && [ "$4" = "get" ] && [ "$5" = "--json" ]; then
  [ -z "${HQ_PREFLIGHT_DEFAULT_CALLS:-}" ] || printf 'default\n' >> "$HQ_PREFLIGHT_DEFAULT_CALLS"
  printf '%s\n' "${HQ_DEFAULT_COMPANY_JSON:-}"
elif [ "$1" = "mesh" ] && [ "$2" = "context" ] && [ "$3" = "reconcile" ]; then
  [ -z "${HQ_RECONCILE_PID_FILE:-}" ] || printf '%s\n' "$$" >> "$HQ_RECONCILE_PID_FILE"
  observation=""
  offline=0
  shift 3
  while [ $# -gt 0 ]; do
    case "$1" in
      --observation-file) observation="${2:-}"; shift 2 ;;
      --offline) offline=1; shift ;;
      *) shift ;;
    esac
  done
  if [ "$offline" -eq 1 ]; then
    [ -z "${HQ_PREFLIGHT_CALLS:-}" ] || printf 'offline\n' >> "$HQ_PREFLIGHT_CALLS"
    [ -z "${HQ_PREFLIGHT_DELAY:-}" ] || sleep "$HQ_PREFLIGHT_DELAY"
  fi
  if [ -n "${HQ_RECONCILE_CAPTURE:-}" ] && [ -n "$observation" ]; then
    cat "$observation" >> "$HQ_RECONCILE_CAPTURE"
  fi
  if [ -n "${HQ_RECONCILE_EXIT:-}" ]; then
    printf '%s\n' "${HQ_RECONCILE_STDERR:-error: unknown command}" >&2
    exit "$HQ_RECONCILE_EXIT"
  fi
  if [ "${HQ_RECONCILE_SLEEP:-0}" != "0" ]; then
    sleep "$HQ_RECONCILE_SLEEP"
  fi
  result="${HQ_RECONCILE_RESULT:-}"
  if [ -n "$observation" ] && command -v jq >/dev/null 2>&1; then
    sid="$(jq -r '.identity.sessionId // empty' "$observation")"
    op="$(jq -r '.clientOperationId // empty' "$observation")"
    result="$(printf '%s' "$result" | jq -c --arg sid "$sid" --arg op "$op" 'if type == "object" then .sessionId = $sid | .clientOperationId = $op else . end' 2>/dev/null || printf '%s' "$result")"
  fi
  if [ "$offline" -eq 1 ] && [ "${HQ_RECONCILE_WRITE_STATE:-}" = "1" ] && [ -n "$observation" ]; then
    sid="$(jq -r '.identity.sessionId // empty' "$observation")"
    mkdir -p "${HQ_WORK_CONTEXT_ROOT}/sessions/$sid"
    printf '%s\n' "$result" > "${HQ_WORK_CONTEXT_ROOT}/sessions/$sid.json"
    printf '%s\n' "${HQ_RECONCILE_BOARD:-board context}" > "${HQ_WORK_CONTEXT_ROOT}/sessions/$sid/board.md"
  fi
  printf '%s\n' "$result"
fi
HQ
chmod +x "$SANDBOX/bin/hq"

# Resolve the real hq-flags client path without network or credentials.
printf '%s\n' '{"name":"@indigoai-us/hq-cli"}' > "$SANDBOX/package.json"
mkdir -p "$SANDBOX/node_modules/@indigoai-us/hq-flags-client" "$SANDBOX/node_modules/@indigoai-us/hq-cloud"
printf '%s\n' '{"type":"module","exports":{".":{"import":"./index.js"}}}' \
  > "$SANDBOX/node_modules/@indigoai-us/hq-flags-client/package.json"
cat > "$SANDBOX/node_modules/@indigoai-us/hq-flags-client/index.js" <<'JS'
export const createFlagClient = () => ({
  ready: async () => {},
  snapshot: () => ({flags: {
    "hooks.work-mesh-daemon-not-loaded-warning": process.env.HQ_TEST_FLAG_ENABLED === "true",
  }}),
  close: () => {},
});
JS
printf '%s\n' '{"type":"module","exports":{".":{"import":"./index.js"}}}' \
  > "$SANDBOX/node_modules/@indigoai-us/hq-cloud/package.json"
printf '%s\n' 'export const loadCachedTokens = () => ({idToken:"test-token"});' \
  > "$SANDBOX/node_modules/@indigoai-us/hq-cloud/index.js"

# --- missing CLI warns instead of silently skipping the bind reconcile ------
mkdir -p "$SANDBOX/no-hq"
SID=sid-no-hq-cli
missing_hq_err="$SANDBOX/missing-hq.err"
if ! env PATH="$SANDBOX/no-hq:/usr/bin:/bin" HOME="$HOME_DIR" WORK_MESH_HOME="$WORK_MESH_HOME" \
  HQ_ROOT="$HQ" HQ_WORK_MESH_RECONCILE_STUB=0 HQ_HQ_SESSION_NO_CLI=1 \
  HQ_SESSION_ID="$SID" bash "$BIND" --company acme --root "$HQ" \
  >/dev/null 2>"$missing_hq_err"; then
  fail "trusted bind should remain non-fatal when hq is missing"
fi
grep -Fqx 'Work Mesh reconcile skipped: hq CLI not found on PATH.' "$missing_hq_err" \
  && pass "missing hq CLI emits a one-line Work Mesh warning" \
  || fail "missing hq CLI warning was absent"

# --- daemon warning stays off by default and can be enabled by hq-flags -----
SID=sid-daemon-not-loaded-default-off
default_off_calls="$SANDBOX/daemon-default-off.calls"
default_off_err="$SANDBOX/daemon-default-off.err"
env -u HQ_FLAGS_API_URL -u HQ_COMPANY_UID PATH="$SANDBOX/bin:$PATH" HOME="$HOME_DIR" WORK_MESH_HOME="$WORK_MESH_HOME" \
  HQ_ROOT="$HQ" HQ_WORK_MESH_RECONCILE_STUB=0 HQ_HQ_SESSION_NO_CLI=1 \
  HQ_DAEMON_STATUS_CALLS="$default_off_calls" \
  HQ_DAEMON_STATUS_JSON='{"ok":true,"running":false,"message":"LaunchAgent ai.getindigo.hq-mesh-daemon: installed (not loaded)"}' \
  HQ_SESSION_ID="$SID" bash "$BIND" --company acme --root "$HQ" \
  >/dev/null 2>"$default_off_err"
[ ! -s "$default_off_err" ] && [ ! -e "$default_off_calls" ] \
  && pass "daemon warning flag is off by default" \
  || fail "daemon warning ran without an enabled flag: $(cat "$default_off_err" 2>/dev/null)"

SID=sid-daemon-not-loaded-flag-on
not_loaded_calls="$SANDBOX/daemon-not-loaded.calls"
not_loaded_err="$SANDBOX/daemon-not-loaded.err"
env PATH="$SANDBOX/bin:$PATH" HOME="$HOME_DIR" WORK_MESH_HOME="$WORK_MESH_HOME" \
  HQ_ROOT="$HQ" HQ_WORK_MESH_RECONCILE_STUB=0 HQ_HQ_SESSION_NO_CLI=1 \
  HQ_FLAGS_API_URL=https://flags.invalid HQ_COMPANY_UID=cmp_FIXTURE HQ_TEST_FLAG_ENABLED=true \
  HQ_DAEMON_STATUS_CALLS="$not_loaded_calls" \
  HQ_DAEMON_STATUS_JSON='{"ok":true,"running":false,"message":"LaunchAgent ai.getindigo.hq-mesh-daemon: installed (not loaded)"}' \
  HQ_SESSION_ID="$SID" bash "$BIND" --company acme --root "$HQ" \
  >/dev/null 2>"$not_loaded_err"
grep -Fqx 'Work Mesh daemon is installed but not loaded; start it with: hq daemon install' "$not_loaded_err" \
  && [ -s "$not_loaded_calls" ] \
  && pass "enabled daemon warning emits the start command" \
  || fail "enabled daemon warning was absent: $(cat "$not_loaded_err" 2>/dev/null)"

SID=sid-daemon-loaded-flag-on
loaded_err="$SANDBOX/daemon-loaded.err"
env PATH="$SANDBOX/bin:$PATH" HOME="$HOME_DIR" WORK_MESH_HOME="$WORK_MESH_HOME" \
  HQ_ROOT="$HQ" HQ_WORK_MESH_RECONCILE_STUB=0 HQ_HQ_SESSION_NO_CLI=1 \
  HQ_FLAGS_API_URL=https://flags.invalid HQ_COMPANY_UID=cmp_FIXTURE HQ_TEST_FLAG_ENABLED=true \
  HQ_DAEMON_STATUS_JSON='{"ok":true,"running":true,"message":"LaunchAgent ai.getindigo.hq-mesh-daemon: loaded"}' \
  HQ_SESSION_ID="$SID" bash "$BIND" --company acme --root "$HQ" \
  >/dev/null 2>"$loaded_err"
[ ! -s "$loaded_err" ] \
  && pass "loaded daemon emits no warning" \
  || fail "loaded daemon emitted a warning: $(cat "$loaded_err" 2>/dev/null)"

reset_spool() {
  if [ -f "$SANDBOX/reconcile.pids" ]; then
    while IFS= read -r reconcile_pid; do
      case "$reconcile_pid" in ''|*[!0-9]*) continue ;; esac
      retry=0
      while kill -0 "$reconcile_pid" 2>/dev/null && [ "$retry" -lt 200 ]; do
        sleep 0.05
        retry=$((retry + 1))
      done
    done < "$SANDBOX/reconcile.pids"
    : > "$SANDBOX/reconcile.pids"
  fi
  rm -rf "$HOME_DIR/.hq"
  mkdir -p "$HOME_DIR/.hq/work-mesh" "$HOME_DIR/.hq/work-context/sessions" "$WORK_MESH_SEQ_DIR"
  : >"$WORK_MESH_SPOOL"
}

# --- 1) Bound by skill (meta + trusted reconcile before turn_end) ---
reset_spool
SID=sid-skill-1
mkdir -p "$HQ/workspace/sessions/$SID"
printf '%s\n' "$SID" > "$HQ/workspace/sessions/.current"
export HQ_ROOT="$HQ"
export CLAUDE_PROJECT_DIR="$HQ"
export CLAUDE_CODE_SESSION_ID="$SID"
export HQ_WORK_MESH_RECONCILE_LOG="$SANDBOX/recon-skill.log"
: >"$HQ_WORK_MESH_RECONCILE_LOG"

# Skill bind writes meta + trusted observation (stubbed reconcile)
bash "$HQ/core/scripts/work-mesh-live-bind-trusted.sh" \
  --root "$HQ" --session "$SID" \
  --company acme --project work-mesh-live --task US-3

meta="$HQ/workspace/sessions/$SID/meta.yaml"
grep -q 'company_slug: acme' "$meta" && pass "skill wrote company_slug" || fail "meta company missing"
grep -q 'project: work-mesh-live' "$meta" && pass "skill wrote project" || fail "meta project missing"
grep -q 'task: US-3' "$meta" && pass "skill wrote task" || fail "meta task missing"
grep -q 'reconcile-trusted' "$HQ_WORK_MESH_RECONCILE_LOG" \
  && pass "skill triggered trusted reconcile observation" \
  || fail "no trusted reconcile log"

# Binding exists before first turn_end
env HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$REPO_ROOT" HQ_WORK_MESH_RECONCILE_STUB=1 \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$TURN_END" <<<"{\"session_id\":\"$SID\"}" >/dev/null
# Assert meta still bound at turn_end time
grep -q 'project: work-mesh-live' "$meta" \
  && pass "binding present before/at first turn_end" \
  || fail "binding lost at turn_end"

# --- 2) Bound by dispatch envelope (HQ_SPAWN_*) ---
reset_spool
SID=sid-spawn-1
export HQ_SPAWN_COMPANY=acme
export HQ_SPAWN_PROJECT=dispatch-proj
export HQ_SPAWN_TASK=US-9
export CLAUDE_CODE_SESSION_ID="$SID"
export HQ_ROOT="$REPO_ROOT"
env HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$REPO_ROOT" HQ_WORK_MESH_RECONCILE_STUB=1 \
  HQ_SPAWN_COMPANY=acme HQ_SPAWN_PROJECT=dispatch-proj HQ_SPAWN_TASK=US-9 \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$SESSION_START" <<<"{\"session_id\":\"$SID\",\"cwd\":\"/tmp\"}" >/dev/null
line="$(tail -n1 "$WORK_MESH_SPOOL")"
echo "$line" | jq -e '.kind=="session_start" and .companySlug=="acme" and .project=="dispatch-proj" and .task=="US-9"' >/dev/null \
  && pass "dispatch envelope binds session_start" \
  || fail "spawn bind: $line"
# trustedContext in reconcile path: marker written
[ -f "$HOME_DIR/.hq/work-context/sessions/$SID.live-binding" ] \
  && grep -q 'project=dispatch-proj' "$HOME_DIR/.hq/work-context/sessions/$SID.live-binding" \
  && pass "spawn wrote live-binding marker" \
  || fail "spawn live-binding missing"
unset HQ_SPAWN_COMPANY HQ_SPAWN_PROJECT HQ_SPAWN_TASK

# --- 2b) SessionStart binds an enabled human device default ---
reset_spool
SID=sid-device-default-1
cp "$SESSION_START" "$HQ/core/hooks/SessionStart/"
cp "$REPO_ROOT/core/hooks/SessionStart/preflight-fixtures.json" "$HQ/core/hooks/SessionStart/"
chmod +x "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh"
preflight_fixture() {
  jq -c --arg c "$1" '.fixtures[] | select(.classification == $c)' \
    "$REPO_ROOT/core/hooks/SessionStart/preflight-fixtures.json"
}
env PATH="$SANDBOX/bin:$PATH" HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$HQ" HQ_WORK_MESH_RECONCILE_STUB=0 \
  HQ_RECONCILE_RESULT="$(preflight_fixture needs_project)" \
  HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"acme","enabled":true,"needsChoice":false,"source":"configured"}' \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh" <<<"{\"session_id\":\"$SID\",\"cwd\":\"/tmp\"}" >/dev/null
line="$(tail -n1 "$WORK_MESH_SPOOL")"
if echo "$line" | jq -e '.kind=="session_start" and .companySlug=="acme"' >/dev/null; then
  fail "device default was promoted into session_start companySlug: $line"
else
  pass "device default remains outside trusted session_start context"
fi
grep -qx 'company_source: device_default' "$HQ/workspace/sessions/$SID/meta.yaml" \
  && pass "SessionStart records device_default source" \
  || fail "device-default source missing from SessionStart meta"

# --- 2c) conflicting cwd wins over a device default before scope minting ---
reset_spool
SID=sid-device-default-conflict
capture="$SANDBOX/device-default-conflict-observations.jsonl"
: > "$capture"
err="$SANDBOX/device-default-conflict.err"
env PATH="$SANDBOX/bin:$PATH" HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$HQ" HQ_RECONCILE_CAPTURE="$capture" \
  HQ_WORK_MESH_RECONCILE_STUB=0 \
  HQ_RECONCILE_RESULT="$(preflight_fixture company_conflict)" \
  HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"acme","enabled":true,"needsChoice":false,"source":"configured"}' \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh" \
  <<<"{\"session_id\":\"$SID\",\"cwd\":\"$HQ/companies/otherco/projects/x\"}" >/dev/null 2>"$err"
[ ! -f "$HQ/workspace/sessions/$SID/meta.yaml" ] \
  && pass "cwd conflict leaves device-default session unbound" \
  || fail "cwd conflict wrote a device-default meta binding"
line="$(tail -n1 "$WORK_MESH_SPOOL")"
echo "$line" | jq -e 'has("companySlug") | not' >/dev/null \
  && pass "cwd conflict does not enqueue default company" \
  || fail "cwd conflict enqueued default company: $line"
jq -e --arg cwd "$HQ/companies/otherco/projects/x" \
  '.cwd==$cwd and ((.trustedContext // {}) | has("companySlug") | not)' "$capture" >/dev/null \
  && pass "resolver receives cwd without a trusted device default" \
  || fail "resolver observation trusted the device default"
[ ! -s "$err" ] && grep -q "$SID work-mesh: company_conflict; leaving device-default session unbound" "$HOME_DIR/.hq/work-context/sessionstart-debug.log" \
  && pass "cwd conflict notice goes to debug log, stderr empty" \
  || fail "cwd conflict notice: stderr=$(cat "$err" 2>/dev/null)"

# --- 2d) failed or noncanonical preflight never promotes the device default ---
for preflight_case in garbage timeout cli-error; do
  reset_spool
  SID="sid-device-default-$preflight_case"
  err="$SANDBOX/device-default-$preflight_case.err"
  reconcile_result='not json at all'
  reconcile_sleep=0
  reconcile_exit=""
  # cli-error: an older or signed-out hq on a fresh install fails reconcile.
  [ "$preflight_case" = "cli-error" ] && reconcile_exit=1
  if [ "$preflight_case" = "timeout" ]; then
    reconcile_result="$(preflight_fixture needs_project)"
    reconcile_sleep=5
  fi
  env PATH="$SANDBOX/bin:$PATH" HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
    WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$HQ" HQ_WORK_CONTEXT_ROOT="$HOME_DIR/.hq/work-context" \
    HQ_WORK_MESH_RECONCILE_STUB=0 HQ_RECONCILE_RESULT="$reconcile_result" HQ_RECONCILE_SLEEP="$reconcile_sleep" HQ_RECONCILE_EXIT="$reconcile_exit" \
    HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"acme","enabled":true,"needsChoice":false,"source":"configured"}' \
    CLAUDE_CODE_SESSION_ID="$SID" \
    bash "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh" \
    <<<"{\"session_id\":\"$SID\",\"cwd\":\"/tmp\"}" >/dev/null 2>"$err" && rc=0 || rc=$?
  [ "$rc" -eq 0 ] \
    && pass "$preflight_case preflight exits 0" \
    || fail "$preflight_case preflight exited $rc"
  [ ! -f "$HQ/workspace/sessions/$SID/meta.yaml" ] \
    && pass "$preflight_case preflight leaves device-default session unbound" \
    || fail "$preflight_case preflight wrote a device-default meta binding"
  # Regression (Windows fresh install, Oct 2026): an unresolved preflight must
  # not write stderr, or Claude Code shows it as a SessionStart hook error.
  [ ! -s "$err" ] \
    && pass "$preflight_case preflight writes nothing to stderr" \
    || fail "$preflight_case preflight stderr: $(cat "$err" 2>/dev/null)"
  grep -q "$SID work-mesh: preflight unresolved; leaving device-default session unbound" "$HOME_DIR/.hq/work-context/sessionstart-debug.log" \
    && pass "$preflight_case preflight notice goes to debug log" \
    || fail "$preflight_case preflight debug-log notice missing"
done

# --- 2d1) debug log is size-capped (~256 KB trigger, ~64 KB kept) ---
reset_spool
SID=sid-device-default-logcap
err="$SANDBOX/device-default-logcap.err"
cap_log="$HOME_DIR/.hq/work-context/sessionstart-debug.log"
mkdir -p "$HOME_DIR/.hq/work-context"
awk 'BEGIN { for (i = 0; i < 6000; i++) printf "2026-01-01T00:00:00Z old-sid filler line %06d padding padding\n", i }' >"$cap_log"
[ "$(wc -c <"$cap_log" | tr -d '[:space:]')" -gt 262144 ] || fail "log cap: seed log not oversized"
env PATH="$SANDBOX/bin:$PATH" HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$HQ" HQ_WORK_CONTEXT_ROOT="$HOME_DIR/.hq/work-context" \
  HQ_WORK_MESH_RECONCILE_STUB=0 HQ_RECONCILE_RESULT='not json at all' HQ_RECONCILE_SLEEP=0 HQ_RECONCILE_EXIT="" \
  HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"acme","enabled":true,"needsChoice":false,"source":"configured"}' \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh" \
  <<<"{\"session_id\":\"$SID\",\"cwd\":\"/tmp\"}" >/dev/null 2>"$err" && rc=0 || rc=$?
cap_size="$(wc -c <"$cap_log" | tr -d '[:space:]')"
[ "$rc" -eq 0 ] && pass "log cap: hook exits 0" || fail "log cap: hook exited $rc"
[ ! -s "$err" ] && pass "log cap: no stderr" || fail "log cap: stderr: $(cat "$err" 2>/dev/null)"
[ "$cap_size" -le 262144 ] && pass "log cap: oversized log trimmed ($cap_size bytes)" \
  || fail "log cap: log still $cap_size bytes"
tail -n 1 "$cap_log" | grep -q "$SID work-mesh: preflight unresolved; leaving device-default session unbound" \
  && pass "log cap: newest notice is last line" || fail "log cap: newest notice missing after trim"

# --- 2d2) no configured default is intentionally silent ---
reset_spool
SID=sid-device-default-none
err="$SANDBOX/device-default-none.err"
env PATH="$SANDBOX/bin:$PATH" HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$HQ" HQ_WORK_CONTEXT_ROOT="$HOME_DIR/.hq/work-context" \
  HQ_WORK_MESH_RECONCILE_STUB=0 \
  HQ_RECONCILE_RESULT="$(preflight_fixture needs_company)" \
  HQ_DEFAULT_COMPANY_JSON='{"ok":true,"enabled":false,"needsChoice":false,"source":"disabled"}' \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh" \
  <<<"{\"session_id\":\"$SID\"}" >/dev/null 2>"$err"
[ ! -s "$err" ] && pass "no-default preflight stays silent" || fail "no-default preflight wrote stderr"
[ ! -f "$HQ/workspace/sessions/$SID/meta.yaml" ] && pass "no-default preflight writes no binding" || fail "no-default preflight wrote binding"

# --- 2e) a new session stays eligible when preflight creates local state ---
reset_spool
SID=sid-device-default-preflight-state
env PATH="$SANDBOX/bin:$PATH" HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$HQ" HQ_WORK_CONTEXT_ROOT="$HOME_DIR/.hq/work-context" \
  HQ_WORK_MESH_RECONCILE_STUB=0 HQ_RECONCILE_WRITE_STATE=1 \
  HQ_RECONCILE_RESULT="$(preflight_fixture needs_project)" \
  HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"acme","enabled":true,"needsChoice":false,"source":"configured"}' \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh" \
  <<<"{\"session_id\":\"$SID\",\"cwd\":\"/tmp\"}" >/dev/null
grep -qx 'company_slug: acme' "$HQ/workspace/sessions/$SID/meta.yaml" \
  && pass "preflight-created state does not block new-session meta binding" \
  || fail "preflight-created state blocked new-session meta binding"
jq -e '.company_slug == "acme"' "$HQ/workspace/sessions/$SID/scope-capability.json" >/dev/null \
  && pass "preflight-created state does not block new-session scope binding" \
  || fail "preflight-created state blocked new-session scope binding"

# --- 2f) SessionStart cache keeps synchronous binding output and caches only fresh results ---
reset_spool
cp "$SESSION_START" "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh"
cache_calls="$SANDBOX/preflight-cache-calls"
cache_default_calls="$SANDBOX/preflight-cache-default-calls"
cache_conflict_cwd="$HQ/companies/otherco/projects/cache-conflict"
cache_project_cwd="$HQ/companies/acme/projects/cache-project"
cache_run() {
  local cache_case=$1 cache_mode=$2 cache_sid="sid-cache-${1}-${2}" cache_cwd="$cache_project_cwd"
  if [ "${3:-}" ]; then cache_cwd=$3
  elif [ "$cache_case" = company_conflict ]; then cache_cwd="$cache_conflict_cwd"; fi
  rm -f "$HOME_DIR/.hq/work-context/sessions/$cache_sid.json" "$HOME_DIR/.hq/work-context/sessions/$cache_sid/board.md"
  rm -f "$HQ/workspace/sessions/$cache_sid/meta.yaml" "$HQ/workspace/sessions/$cache_sid/scope-capability.json"
  local fixture
  fixture="$(preflight_fixture "$cache_case")"
  if [ "$cache_case" = needs_project ]; then
    fixture="$(printf '%s' "$fixture" | jq -c '. + {decision:{decisionId:"decision-fixture",askAfter:true,options:[{optionId:"existing",label:"Existing project"}]}}')"
  fi
  env PATH="${cache_path_prefix:+$cache_path_prefix:}$SANDBOX/bin:$PATH" HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" \
    WORK_MESH_SPOOL="$WORK_MESH_SPOOL" WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" \
    HQ_ROOT="$HQ" HQ_WORK_CONTEXT_ROOT="$HOME_DIR/.hq/work-context" \
    HQ_AGENT_IDENTITY_FILE="$SANDBOX/agent-identity.json" \
    HQ_WORK_MESH_RECONCILE_STUB=0 HQ_RECONCILE_RESULT="$fixture" HQ_RECONCILE_WRITE_STATE=1 \
    HQ_PREFLIGHT_CALLS="$cache_calls" HQ_PREFLIGHT_DEFAULT_CALLS="$cache_default_calls" HQ_PREFLIGHT_DELAY=0.35 \
    HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"acme","enabled":true,"needsChoice":false,"source":"configured"}' \
    CLAUDE_CODE_SESSION_ID="$cache_sid" \
    bash "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh" \
    <<<"{\"session_id\":\"$cache_sid\",\"cwd\":\"$cache_cwd\"}" \
    >"$SANDBOX/$cache_case-$cache_mode.out" 2>"$SANDBOX/$cache_case-$cache_mode.err" || local hook_rc=$?
  printf '%s\n' "${hook_rc:-0}" >"$SANDBOX/$cache_case-$cache_mode.rc"
  if [ -f "$HQ/workspace/sessions/$cache_sid/meta.yaml" ]; then
    grep -E '^(company_slug|company_source):' "$HQ/workspace/sessions/$cache_sid/meta.yaml" >"$SANDBOX/$cache_case-$cache_mode.meta"
  else
    : >"$SANDBOX/$cache_case-$cache_mode.meta"
  fi
}
cache_turn_start() {
  local sid=$1 output=$2
  env HOME="$HOME_DIR" WORK_MESH_HOME="$HOME_DIR" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
    WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$HQ" CLAUDE_CODE_SESSION_ID="$sid" \
    bash "$TURN_START" <<<"{\"session_id\":\"$sid\",\"prompt\":\"help me choose project\"}" \
    >"$output" 2>"$output.err"
}
cache_file_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null
}
# A chmod that treats "--" after the mode the way BSD chmod (macOS) does: it is
# a file name, so the real paths are changed, "chmod: --: No such file or
# directory" is printed and the exit status is 1. GNU chmod accepts the form,
# so without this a Linux run cannot see a "chmod MODE -- FILE && mv" chain
# that never reaches its mv on macOS.
cache_real_chmod="$(command -v chmod)"
cache_bsd_chmod_dir="$SANDBOX/bsd-chmod-bin"
mkdir -p "$cache_bsd_chmod_dir"
{
  printf '#!/usr/bin/env bash\n'
  printf 'real=%q\n' "$cache_real_chmod"
  cat <<'SHIM'
operands=()
mode_seen=0
dashdash_after_mode=0
for arg in "$@"; do
  if [ "$mode_seen" -eq 0 ]; then
    case "$arg" in
      --|-[RfhvHLP]*) ;;
      *) mode_seen=1 ;;
    esac
    operands+=("$arg")
  elif [ "$arg" = "--" ]; then
    dashdash_after_mode=1
  else
    operands+=("$arg")
  fi
done
"$real" "${operands[@]}"
rc=$?
if [ "$dashdash_after_mode" -eq 1 ]; then
  echo 'chmod: --: No such file or directory' >&2
  exit 1
fi
exit "$rc"
SHIM
} > "$cache_bsd_chmod_dir/chmod"
"$cache_real_chmod" +x "$cache_bsd_chmod_dir/chmod"
: >"$SANDBOX/bsd-chmod-probe"
if "$cache_bsd_chmod_dir/chmod" 600 -- "$SANDBOX/bsd-chmod-probe" 2>/dev/null; then
  fail "BSD chmod shim accepted -- after the mode"
elif "$cache_bsd_chmod_dir/chmod" 640 "$SANDBOX/bsd-chmod-probe" 2>/dev/null \
  && [ "$(cache_file_mode "$SANDBOX/bsd-chmod-probe")" = 640 ]; then
  pass "BSD chmod shim rejects -- after the mode and still changes modes"
else
  fail "BSD chmod shim did not change a mode without --"
fi
cache_path_prefix=""
: >"$cache_calls"
: >"$cache_default_calls"
for cache_case in needs_project company_conflict; do
  mkdir -p "$HOME_DIR/.hq/work-context"
  printf '{"defaultCompany":"initial-%s"}\n' "$cache_case" > "$HOME_DIR/.hq/work-context/config.json"
  mkdir -p "$cache_project_cwd/.git"
  git -C "$cache_project_cwd" init -q
  if [ "$cache_case" = company_conflict ]; then
    mkdir -p "$cache_conflict_cwd"
    git -C "$cache_conflict_cwd" init -q
  fi
  cache_run "$cache_case" missing
  cp "$SANDBOX/$cache_case-missing.out" "$SANDBOX/$cache_case-reference.out"
  cp "$SANDBOX/$cache_case-missing.err" "$SANDBOX/$cache_case-reference.err"
  cp "$SANDBOX/$cache_case-missing.meta" "$SANDBOX/$cache_case-reference.meta"
  cp "$SANDBOX/$cache_case-missing.rc" "$SANDBOX/$cache_case-reference.rc"
  cp "$HOME_DIR/.hq/work-context/sessions/sid-cache-$cache_case-missing.json" "$SANDBOX/$cache_case-reference.state"
  cp "$HOME_DIR/.hq/work-context/sessions/sid-cache-$cache_case-missing/board.md" "$SANDBOX/$cache_case-reference.board"
  if [ "$cache_case" = needs_project ]; then
    cache_turn_start "sid-cache-$cache_case-missing" "$SANDBOX/$cache_case-reference.turn"
  fi
  jq '.createdAt -= 60' "$HOME_DIR/.hq/work-context/sessionstart-preflight-cache.json" \
    > "$SANDBOX/aged-cache.json" && mv "$SANDBOX/aged-cache.json" "$HOME_DIR/.hq/work-context/sessionstart-preflight-cache.json"
  cache_created_before="$(jq -r '.createdAt' "$HOME_DIR/.hq/work-context/sessionstart-preflight-cache.json")"
  cache_run "$cache_case" fresh
  cmp -s "$SANDBOX/$cache_case-reference.out" "$SANDBOX/$cache_case-fresh.out" \
    && cmp -s "$SANDBOX/$cache_case-reference.err" "$SANDBOX/$cache_case-fresh.err" \
    && cmp -s "$SANDBOX/$cache_case-reference.meta" "$SANDBOX/$cache_case-fresh.meta" \
    && cmp -s "$SANDBOX/$cache_case-reference.rc" "$SANDBOX/$cache_case-fresh.rc" \
    && pass "$cache_case fresh-cache output matches synchronous reference" \
    || fail "$cache_case fresh-cache output differs from synchronous reference"
  fresh_state="$HOME_DIR/.hq/work-context/sessions/sid-cache-$cache_case-fresh.json"
  fresh_board="$HOME_DIR/.hq/work-context/sessions/sid-cache-$cache_case-fresh/board.md"
  state_cmp=missing
  board_cmp=missing
  [ -f "$fresh_state" ] && [ -f "$fresh_board" ] \
    && jq -S 'del(.sessionId,.clientOperationId)' "$fresh_state" >"$SANDBOX/$cache_case-fresh.state.norm" \
    && jq -S 'del(.sessionId,.clientOperationId)' "$SANDBOX/$cache_case-reference.state" >"$SANDBOX/$cache_case-reference.state.norm" \
    && { cmp -s "$SANDBOX/$cache_case-fresh.state.norm" "$SANDBOX/$cache_case-reference.state.norm" && state_cmp=match || state_cmp=differ; } \
    && { cmp -s "$fresh_board" "$SANDBOX/$cache_case-reference.board" && board_cmp=match || board_cmp=differ; } \
    && [ "$state_cmp" = match ] && [ "$board_cmp" = match ] \
    && pass "$cache_case cache hit materializes session and board artifacts" \
    || fail "$cache_case cache hit missed synchronous session or board artifacts"
  if [ "$cache_case" = needs_project ]; then
    cache_turn_start "sid-cache-$cache_case-fresh" "$SANDBOX/$cache_case-fresh.turn"
    sed 's/sid-cache-needs_project-missing/__SID__/g' "$SANDBOX/$cache_case-reference.turn" > "$SANDBOX/$cache_case-reference.turn.norm"
    sed 's/sid-cache-needs_project-fresh/__SID__/g' "$SANDBOX/$cache_case-fresh.turn" > "$SANDBOX/$cache_case-fresh.turn.norm"
    cmp -s "$SANDBOX/$cache_case-reference.turn.norm" "$SANDBOX/$cache_case-fresh.turn.norm" \
      && pass "first UserPromptSubmit matches synchronous decision and board output" \
      || fail "first UserPromptSubmit differs after cached SessionStart"
  fi
  # Same cache hit with a BSD-style chmod first on PATH: the restore must not
  # depend on chmod accepting "--" after the mode.
  before_bsd="$(wc -l < "$cache_calls")"
  cache_path_prefix="$cache_bsd_chmod_dir"
  cache_run "$cache_case" bsdchmod
  cache_path_prefix=""
  after_bsd="$(wc -l < "$cache_calls")"
  bsd_sessions="$HOME_DIR/.hq/work-context/sessions"
  bsd_state="$bsd_sessions/sid-cache-$cache_case-bsdchmod.json"
  bsd_board="$bsd_sessions/sid-cache-$cache_case-bsdchmod/board.md"
  [ "$after_bsd" -eq "$before_bsd" ] \
    && pass "$cache_case BSD-chmod run is a cache hit" \
    || fail "$cache_case BSD-chmod run did not hit the preflight cache"
  [ -f "$bsd_state" ] && [ -f "$bsd_board" ] \
    && jq -S 'del(.sessionId,.clientOperationId)' "$bsd_state" >"$SANDBOX/$cache_case-bsd.state.norm" \
    && jq -S 'del(.sessionId,.clientOperationId)' "$SANDBOX/$cache_case-reference.state" >"$SANDBOX/$cache_case-reference.state.norm" \
    && cmp -s "$SANDBOX/$cache_case-bsd.state.norm" "$SANDBOX/$cache_case-reference.state.norm" \
    && cmp -s "$bsd_board" "$SANDBOX/$cache_case-reference.board" \
    && pass "$cache_case cache hit restores session state and board under BSD chmod" \
    || fail "$cache_case cache hit did not restore session state or board under BSD chmod"
  bsd_modes="state=$(cache_file_mode "$bsd_state") board=$(cache_file_mode "$bsd_board") dir=$(cache_file_mode "$bsd_sessions/sid-cache-$cache_case-bsdchmod")"
  [ "$bsd_modes" = "state=600 board=600 dir=700" ] \
    && pass "$cache_case restored session state and board are 600 in a 700 folder" \
    || fail "$cache_case restored modes are wrong: $bsd_modes"
  bsd_tmp_left="$(find "$HOME_DIR/.hq/work-context" \( -name '*.tmp' -o -name '.sessionstart-preflight-cache.*' \) | sort)"
  [ -z "$bsd_tmp_left" ] \
    && pass "$cache_case cache hit leaves no temporary file" \
    || fail "$cache_case cache hit left temporary files: $bsd_tmp_left"
  cache_created_after="$(jq -r '.createdAt' "$HOME_DIR/.hq/work-context/sessionstart-preflight-cache.json")"
  [ "$cache_created_before" = "$cache_created_after" ] \
    && pass "$cache_case cache hit preserves original TTL timestamp" \
    || fail "$cache_case cache hit refreshed the TTL timestamp"
  before_stale="$(wc -l < "$cache_calls")"
  mkdir -p "$HOME_DIR/.hq/work-context"
  printf '{"defaultCompany":"changed-%s"}\n' "$cache_case" > "$HOME_DIR/.hq/work-context/config.json"
  printf '{"companyUid":"agt_fixture"}\n' > "$SANDBOX/agent-identity.json"
  cache_run "$cache_case" stale
  after_stale="$(wc -l < "$cache_calls")"
  cmp -s "$SANDBOX/$cache_case-reference.out" "$SANDBOX/$cache_case-stale.out" \
    && cmp -s "$SANDBOX/$cache_case-reference.err" "$SANDBOX/$cache_case-stale.err" \
    && cmp -s "$SANDBOX/$cache_case-reference.meta" "$SANDBOX/$cache_case-stale.meta" \
    && cmp -s "$SANDBOX/$cache_case-reference.rc" "$SANDBOX/$cache_case-stale.rc" \
    && pass "$cache_case stale-cache output matches synchronous reference" \
    || fail "$cache_case stale-cache output differs from synchronous reference"
  [ "$after_stale" -gt "$before_stale" ] \
    && pass "$cache_case config or agent-identity change invalidates preflight cache" \
    || fail "$cache_case config or agent-identity change reused stale preflight cache"
  before_ttl_expiry="$(wc -l < "$cache_calls")"
  jq '.createdAt -= 301' "$HOME_DIR/.hq/work-context/sessionstart-preflight-cache.json" \
    > "$SANDBOX/expired-cache.json" && mv "$SANDBOX/expired-cache.json" "$HOME_DIR/.hq/work-context/sessionstart-preflight-cache.json"
  cache_run "$cache_case" ttl_expired
  after_ttl_expiry="$(wc -l < "$cache_calls")"
  [ "$after_ttl_expiry" -gt "$before_ttl_expiry" ] \
    && pass "$cache_case expired TTL forces synchronous preflight" \
    || fail "$cache_case expired TTL reused the preflight cache"
done

# A cache created with include.path must not survive an included target change.
include_cwd="$HQ/companies/acme/projects/include-config"
mkdir -p "$include_cwd"
git -C "$include_cwd" init -q
printf '[remote "origin"]\n  url = https://example.test/initial.git\n' > "$SANDBOX/git-include.config"
git -C "$include_cwd" config include.path "$SANDBOX/git-include.config"
printf '{"defaultCompany":"include-case"}\n' > "$HOME_DIR/.hq/work-context/config.json"
before_include_seed="$(wc -l < "$cache_calls")"
cache_run needs_project include_seed "$include_cwd"
after_include_seed="$(wc -l < "$cache_calls")"
printf '[remote "origin"]\n  url = https://example.test/changed.git\n' > "$SANDBOX/git-include.config"
cache_run needs_project include_changed "$include_cwd"
after_include_change="$(wc -l < "$cache_calls")"
[ "$after_include_seed" -gt "$before_include_seed" ] && \
  [ "$after_include_change" -gt "$after_include_seed" ] \
  && pass "included git config target change forces synchronous preflight" \
  || fail "included git config target change reused stale preflight cache"

# Measure the five fresh calls end-to-end, using a single CWD/classification so
# the first missing run above has populated the same cache key.
git -C "$cache_project_cwd" config --unset include.path 2>/dev/null || true
git -C "$cache_conflict_cwd" config --unset include.path 2>/dev/null || true
git -C "$include_cwd" config --unset include.path 2>/dev/null || true
mkdir -p "$HOME_DIR/.hq/work-context"
printf '{"defaultCompany":"timing-key"}\n' > "$HOME_DIR/.hq/work-context/config.json"
before_timing_seed="$(wc -l < "$cache_calls")"
cache_run needs_project timing_seed
expected_cache_calls=$((before_timing_seed + 1))
cache_times=()
for cache_sample in 1 2 3 4 5; do
  cache_started="$(now_ms)"
  cache_run needs_project "timing-$cache_sample"
  cache_finished="$(now_ms)"
  cache_times+=("$((cache_finished - cache_started))")
done
cache_median="$(printf '%s\n' "${cache_times[@]}" | sort -n | sed -n '3p')"
cache_times_text="$(printf '%s,' "${cache_times[@]}")"
printf 'fresh preflight-cache samples ms=%s median=%s\n' "${cache_times_text%,}" "$cache_median"
actual_cache_calls="$(wc -l < "$cache_calls")"
[ "$actual_cache_calls" -eq "$expected_cache_calls" ] \
  && pass "fresh-cache repeats skip synchronous preflight" \
  || fail "fresh-cache repeats invoked preflight $actual_cache_calls times, expected $expected_cache_calls"
# The device-default lookup only feeds the repair flag, and only the bind path
# (bound, needs_project, needs_task) reads that flag. company_conflict never
# binds, so its three synchronous preflights above (missing, stale,
# ttl_expired) skip the lookup. Every other synchronous preflight makes one.
expected_default_calls=$((expected_cache_calls - 3))
actual_default_calls="$(wc -l < "$cache_default_calls")"
[ "$actual_default_calls" -eq "$expected_default_calls" ] \
  && pass "fresh-cache repeats skip device-default lookup" \
  || fail "fresh-cache repeats invoked device-default lookup $actual_default_calls times, expected $expected_default_calls"

# --- 2g) every CLI preflight fixture is accepted; shapes outside the set are not ---
# contractVersion pin is 1. To bump: change this assertion, preflight-fixtures.json,
# and hq-cli WORK_CONTEXT_CONTRACT_VERSION plus contracts/preflight/v<N>/. A bump
# on only one side fails that side's pin (and check-preflight-fixtures.sh when
# an installed hq-cli is on the machine).
jq -e '.contractVersion == 1 and .source == "hq-cli contracts/preflight/v1/fixtures.json"' \
  "$REPO_ROOT/core/hooks/SessionStart/preflight-fixtures.json" >/dev/null \
  && pass "vendored fixtures pin contractVersion 1 and name the hq-cli source" \
  || fail "vendored fixture pin"
while IFS= read -r classification; do
  reset_spool
  SID="sid-fixture-$classification"
  err="$SANDBOX/fixture-$classification.err"
  env PATH="$SANDBOX/bin:$PATH" HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
    WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$HQ" HQ_WORK_CONTEXT_ROOT="$HOME_DIR/.hq/work-context" \
    HQ_WORK_MESH_RECONCILE_STUB=0 \
    HQ_RECONCILE_RESULT="$(preflight_fixture "$classification")" \
    HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"acme","enabled":true,"needsChoice":false,"source":"configured"}' \
    CLAUDE_CODE_SESSION_ID="$SID" \
    bash "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh" \
    <<<"{\"session_id\":\"$SID\",\"cwd\":\"/tmp\"}" >/dev/null 2>"$err"
  case "$classification" in
    needs_project|needs_task|bound)
      grep -qx 'company_slug: acme' "$HQ/workspace/sessions/$SID/meta.yaml" \
        && pass "fixture $classification binds" \
        || fail "fixture $classification was rejected"
      grep -q 'preflight rejected' "$err" && fail "fixture $classification rejected notice" || true
      ;;
    company_conflict)
      [ ! -f "$HQ/workspace/sessions/$SID/meta.yaml" ] \
        && [ ! -s "$err" ] \
        && grep -q "$SID work-mesh: company_conflict; leaving device-default session unbound" "$HOME_DIR/.hq/work-context/sessionstart-debug.log" \
        && pass "fixture company_conflict accepted and left unbound" \
        || fail "fixture company_conflict: $(cat "$err" 2>/dev/null)"
      ;;
    needs_company)
      [ ! -s "$err" ] && [ ! -f "$HQ/workspace/sessions/$SID/meta.yaml" ] \
        && pass "fixture needs_company accepted and silent" \
        || fail "fixture needs_company: $(cat "$err" 2>/dev/null)"
      ;;
    unresolved|untracked)
      [ ! -f "$HQ/workspace/sessions/$SID/meta.yaml" ] \
        && [ ! -s "$err" ] \
        && grep -q "$SID work-mesh: preflight unresolved; leaving device-default session unbound" "$HOME_DIR/.hq/work-context/sessionstart-debug.log" \
        && ! grep -q "$SID work-mesh: preflight rejected" "$HOME_DIR/.hq/work-context/sessionstart-debug.log" \
        && pass "fixture $classification accepted without binding" \
        || fail "fixture $classification: $(cat "$err" 2>/dev/null)"
      ;;
    *)
      fail "unexpected fixture classification $classification"
      ;;
  esac
done < <(jq -r '.classifications[]' "$REPO_ROOT/core/hooks/SessionStart/preflight-fixtures.json")

reset_spool
SID=sid-fixture-outside
err="$SANDBOX/fixture-outside.err"
env PATH="$SANDBOX/bin:$PATH" HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$HQ" HQ_WORK_CONTEXT_ROOT="$HOME_DIR/.hq/work-context" \
  HQ_WORK_MESH_RECONCILE_STUB=0 \
  HQ_RECONCILE_RESULT='{"contractVersion":1,"kind":"queued","classification":"migration_pending","delivery":"queued","lifecycle":"open","sessionId":"sid-fixture-outside","clientOperationId":"op-outside"}' \
  HQ_DEFAULT_COMPANY_JSON='{"ok":true,"slug":"acme","enabled":true,"needsChoice":false,"source":"configured"}' \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$HQ/core/hooks/SessionStart/35-work-mesh-session-start.sh" \
  <<<"{\"session_id\":\"$SID\",\"cwd\":\"/tmp\"}" >/dev/null 2>"$err"
[ ! -f "$HQ/workspace/sessions/$SID/meta.yaml" ] \
  && [ ! -s "$err" ] \
  && grep -q "$SID work-mesh: preflight rejected; classification not in contract" "$HOME_DIR/.hq/work-context/sessionstart-debug.log" \
  && pass "migration_pending is not accepted" \
  || fail "outside-set shape was accepted: $(cat "$err" 2>/dev/null)"

# --- 3) Deterministic cwd mapping stays a reconcile concern; hooks pass cwd ---
reset_spool
SID=sid-cwd-1
export CLAUDE_CODE_SESSION_ID="$SID"
env HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$REPO_ROOT" HQ_WORK_MESH_RECONCILE_STUB=1 \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$SESSION_START" <<<"{\"session_id\":\"$SID\",\"cwd\":\"$REPO_ROOT/companies/acme/projects/x\"}" >/dev/null
line="$(tail -n1 "$WORK_MESH_SPOOL")"
echo "$line" | jq -e --arg cwd "$REPO_ROOT/companies/acme/projects/x" \
  '.kind=="session_start" and .cwd==$cwd and (has("project")|not)' >/dev/null \
  && pass "deterministic cwd recorded; no invented project on hook" \
  || fail "cwd mapping: $line"

# --- 4) Ambiguous stays unresolved (auto-session-project quiet; no project) ---
reset_spool
SID=sid-amb-1
mkdir -p "$HOME_DIR/.hq/work-context/sessions"
cat > "$HOME_DIR/.hq/work-context/sessions/$SID.json" <<'JSON'
{"contractVersion":1,"sessionId":"sid-amb-1","contextStatus":"needs_project","updatedAt":"2026-09-04T00:00:00Z"}
JSON
out="$(env HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" HQ_ROOT="$HQ" CLAUDE_PROJECT_DIR="$HQ" \
  "$HQ/.claude/hooks/auto-session-project.sh" \
  <<<"{\"session_id\":\"$SID\",\"prompt\":\"please continue the implementation work\"}" 2>/dev/null || true)"
[ -z "$out" ] && pass "ambiguous/needs_project stays unresolved (shim quiet)" \
  || fail "ambiguous produced context: $out"
[ ! -d "$HQ/companies/acme/projects/please-continue" ] \
  && pass "ambiguous did not create a project folder" \
  || fail "ambiguous created project"

# --- 5) Misfile regression via auto-session-project ---
out="$(env HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" HQ_ROOT="$HQ" CLAUDE_PROJECT_DIR="$HQ" \
  "$HQ/.claude/hooks/auto-session-project.sh" \
  <<<"{\"session_id\":\"sid-mis\",\"prompt\":\"walk through how the work mesh is set up\"}" 2>/dev/null || true)"
[ -z "$out" ] && pass "misfile walkthrough quiet" || fail "misfile not quiet: $out"

# --- 5b) Opaque uppercase company ID still materializes a bound project ---
mkdir -p "$HOME_DIR/.hq/work-context/sessions/sid-case-sensitive"
cat > "$HOME_DIR/.hq/work-context/sessions/sid-case-sensitive.json" <<'JSON'
{
  "contractVersion": 1,
  "sessionId": "sid-case-sensitive",
  "contextStatus": "bound",
  "companySlug": "cmp_FIXTURE",
  "companyUid": "cmp_FIXTURE",
  "projectId": "opaque-id-project",
  "taskId": "US-1",
  "updatedAt": "2026-09-04T00:00:00Z"
}
JSON
cat > "$HOME_DIR/.hq/work-context/sessions/sid-case-sensitive/board.md" <<'MD'
# Board snapshot
- projectId: opaque-id-project
- projectName: Opaque ID Project
## Stories
- US-1 [in_progress] — Synthetic story
MD
out="$(env HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" HQ_ROOT="$HQ" CLAUDE_PROJECT_DIR="$HQ" \
  "$HQ/.claude/hooks/auto-session-project.sh" \
  <<<"{\"session_id\":\"sid-case-sensitive\",\"prompt\":\"continue\"}" 2>/dev/null || true)"
[[ "$out" == *"companies/cmp_FIXTURE/projects/opaque-id-project"* ]] \
  && pass "uppercase company ID reaches auto-session-project" \
  || fail "uppercase company ID was refused by auto-session-project: $out"
[ -f "$HQ/companies/cmp_FIXTURE/projects/opaque-id-project/prd.json" ] \
  && pass "uppercase company project is materialized under its exact manifest key" \
  || fail "uppercase company project prd was not materialized"

# --- 6) Rebind: session_end old + session_start new ---
reset_spool
SID=sid-rebind-1
export CLAUDE_CODE_SESSION_ID="$SID" HQ_ROOT="$REPO_ROOT"
# Seed marker with old project
mkdir -p "$HOME_DIR/.hq/work-context/sessions"
printf 'companySlug=acme\nproject=old-proj\ntask=US-1\n' \
  > "$HOME_DIR/.hq/work-context/sessions/$SID.live-binding"
# State now bound to new project (as organize would write)
cat > "$HOME_DIR/.hq/work-context/sessions/$SID.json" <<'JSON'
{
  "contractVersion": 1,
  "sessionId": "sid-rebind-1",
  "contextStatus": "bound",
  "companySlug": "acme",
  "projectId": "new-proj",
  "taskId": "US-2",
  "updatedAt": "2026-09-04T00:00:00Z"
}
JSON
env HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$REPO_ROOT" \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$REBIND" --session "$SID" --from-state
# Expect session_end then session_start
# Filter kinds
kinds="$(jq -r '.kind' "$WORK_MESH_SPOOL")"
printf '%s\n' "$kinds" | grep >/dev/null -x 'session_end' || true
echo "$kinds" | head -n1 | grep -q session_end \
  && pass "rebind first line session_end" \
  || fail "rebind kinds: $kinds"
echo "$kinds" | tail -n1 | grep -q session_start \
  && pass "rebind last line session_start" \
  || fail "rebind missing session_start: $kinds"
jq -e 'select(.kind=="session_end" and .project=="old-proj")' "$WORK_MESH_SPOOL" >/dev/null \
  && pass "session_end carries old project" || fail "old project missing on end"
jq -e 'select(.kind=="session_start" and .project=="new-proj" and .task=="US-2")' "$WORK_MESH_SPOOL" >/dev/null \
  && pass "session_start carries new project" || fail "new project missing on start"

# Also: turn_start triggers maybe_rebind
reset_spool
SID=sid-rebind-2
printf 'companySlug=acme\nproject=alpha\ntask=\n' \
  > "$HOME_DIR/.hq/work-context/sessions/$SID.live-binding"
cat > "$HOME_DIR/.hq/work-context/sessions/$SID.json" <<'JSON'
{"contractVersion":1,"sessionId":"sid-rebind-2","contextStatus":"bound","companySlug":"acme","projectId":"beta","updatedAt":"2026-09-04T00:00:00Z"}
JSON
env HOME="$HOME" WORK_MESH_HOME="$WORK_MESH_HOME" WORK_MESH_SPOOL="$WORK_MESH_SPOOL" \
  WORK_MESH_SEQ_DIR="$WORK_MESH_SEQ_DIR" HQ_ROOT="$REPO_ROOT" HQ_WORK_MESH_RECONCILE_STUB=1 \
  CLAUDE_CODE_SESSION_ID="$SID" \
  bash "$TURN_START" <<<"{\"session_id\":\"$SID\",\"prompt\":\"please continue the implementation work\"}" >/dev/null
jq -e 'select(.kind=="session_end" and .project=="alpha")' "$WORK_MESH_SPOOL" >/dev/null \
  && pass "turn_start rebind emits session_end" || fail "turn_start no session_end"
jq -e 'select(.kind=="session_start" and .project=="beta")' "$WORK_MESH_SPOOL" >/dev/null \
  && pass "turn_start rebind emits session_start" || fail "turn_start no session_start"

# --- HQ_SPAWN export present in hq-agent-session.sh ---
grep -q 'export HQ_SPAWN_COMPANY=' "$REPO_ROOT/core/scripts/hq-agent-session.sh" \
  && grep -q 'export HQ_SPAWN_PROJECT=' "$REPO_ROOT/core/scripts/hq-agent-session.sh" \
  && grep -q 'export HQ_SPAWN_TASK=' "$REPO_ROOT/core/scripts/hq-agent-session.sh" \
  && pass "hq-agent-session exports HQ_SPAWN_*" \
  || fail "HQ_SPAWN exports missing"

# --- Skills reference shared bind ---
for s in startwork execute-task run-project prd brainstorm deep-plan; do
  if grep -q 'work-mesh-live-bind' "$REPO_ROOT/.claude/skills/$s/SKILL.md"; then
    pass "skill $s references trusted bind"
  else
    fail "skill $s missing trusted bind reference"
  fi
done

echo
echo "work-context-real-launch: ${PASS} passed, ${FAIL} failed"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
