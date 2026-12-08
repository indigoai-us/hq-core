#!/usr/bin/env bash
# hq-core: public
# US-011 — write session meta + reconcile with observation.trustedContext.
# No --trusted CLI flag in hq-cli; trusted bind is the observation field.
set -euo pipefail

ROOT="${HQ_ROOT:-${CLAUDE_PROJECT_DIR:-}}"
if [ -z "$ROOT" ]; then
  ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fi

COMPANY=""
PROJECT=""
TASK=""
SESSION_ID=""
NO_RECONCILE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --company|--company-slug) COMPANY="${2:-}"; shift 2 ;;
    --project) PROJECT="${2:-}"; shift 2 ;;
    --task) TASK="${2:-}"; shift 2 ;;
    --session|--session-id) SESSION_ID="${2:-}"; shift 2 ;;
    --no-reconcile) NO_RECONCILE=1; shift ;;
    --root) ROOT="${2:-}"; shift 2 ;;
    -h|--help)
      sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) shift ;;
  esac
done

HQ_SESSION="$ROOT/core/scripts/hq-session.sh"

# Resolve session id before metadata writes so a known session is pinned even
# when the caller omitted --session-id. Empty `pin` must still be safe on
# macOS Bash 3.2 (`set -u` + `"${pin[@]}"` is an unbound-variable abort).
# shellcheck source=lib/session-id.sh
. "$ROOT/core/scripts/lib/session-id.sh" 2>/dev/null || true
if ! command -v session_id_resolve >/dev/null 2>&1; then
  session_id_is_valid() {
    case "${1:-}" in
      ''|.|..|*[!A-Za-z0-9._-]*) return 1 ;;
    esac
    return 0
  }
  session_id_from_env() {
    local var val
    for var in HQ_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID \
               CODEX_SESSION_ID CODEX_THREAD_ID GROK_SESSION_ID \
               ANTIGRAVITY_CONVERSATION_ID HQ_FLEET_SESSION_ID; do
      val="$(eval "printf '%s' \"\${$var:-}\"" | tr -d '[:space:]')"
      if session_id_is_valid "$val"; then
        printf '%s' "$val"
        return 0
      fi
    done
    return 0
  }

fi

# Trusted authority needs a session id the caller owns: --session or the
# process env. workspace/sessions/.current is last-writer-wins and can name
# another session, so missing caller identity stops before metadata or reconcile
# writes. An invalid --session
# stops the bind, so it cannot fall back to whichever session .current names.
SESSION_TRUSTED=0
if [ -n "$SESSION_ID" ] && ! session_id_is_valid "$SESSION_ID"; then
  printf '%s\n' 'work-mesh-live-bind-trusted: invalid --session id' >&2
  exit 2
fi
if [ -n "$SESSION_ID" ]; then
  SESSION_TRUSTED=1
else
  SESSION_ID="$(session_id_from_env)"
  if [ -n "$SESSION_ID" ]; then
    SESSION_TRUSTED=1
  else
    printf '%s\n' 'work-mesh-live-bind-trusted: caller identity required; pass --session-id <id>; .current cannot authorize metadata writes' >&2
    exit 2
  fi
fi

pin=()
if [ -n "$SESSION_ID" ]; then
  pin=(--session-id "$SESSION_ID")
fi

if [ -n "$COMPANY" ]; then
  bash "$HQ_SESSION" ${pin[@]+"${pin[@]}"} set company_slug "$COMPANY"
fi
if [ -n "$PROJECT" ]; then
  bash "$HQ_SESSION" ${pin[@]+"${pin[@]}"} set project "$PROJECT"
fi
if [ -n "$TASK" ]; then
  bash "$HQ_SESSION" ${pin[@]+"${pin[@]}"} set task "$TASK"
fi

# A project bind is the trusted signal. Stamp the live-binding marker so the
# next hook holds it until reconcile catches up. Company-only binds do not.
# This runs before --no-reconcile so a caller that skips reconcile still holds.
# `hq-session set project` with an unchanged value does not touch the marker,
# so a marker that still names another project (after a revert) is rebound here
# first. That closes the old card and opens one for PROJECT before the stamp.
if [ -n "$PROJECT" ] && [ "$SESSION_TRUSTED" -eq 1 ] && [ -f "$ROOT/core/scripts/lib/work-mesh-live-rebind.sh" ]; then
  # shellcheck source=lib/work-mesh-enqueue.sh
  . "$ROOT/core/scripts/lib/work-mesh-enqueue.sh" 2>/dev/null || true
  # shellcheck source=lib/work-mesh-live-hook.sh
  . "$ROOT/core/scripts/lib/work-mesh-live-hook.sh" 2>/dev/null || true
  # shellcheck source=lib/work-mesh-live-rebind.sh
  . "$ROOT/core/scripts/lib/work-mesh-live-rebind.sh"
  work_mesh_live_read_binding_marker "$SESSION_ID"
  _mb_co="${REPLY%%|*}"
  _mb_rest="${REPLY#*|}"
  _mb_pr="${_mb_rest%%|*}"
  _mb_tk="${_mb_rest#*|}"
  if [ "$_mb_pr" != "$PROJECT" ]; then
    _new_co="${COMPANY:-$_mb_co}"
    work_mesh_live_rebind "$SESSION_ID" "$_mb_co" "$_mb_pr" "$_mb_tk" "$_new_co" "$PROJECT" "$TASK" || true
    _mb_co="$_new_co"
    _mb_pr="$PROJECT"
    _mb_tk="$TASK"
  fi
  if [ -z "$_mb_co" ] && [ -n "$COMPANY" ]; then
    _mb_co="$COMPANY"
  fi
  if [ -z "$_mb_tk" ] && [ -n "$TASK" ]; then
    _mb_tk="$TASK"
  fi
  work_mesh_live_write_binding_marker "$SESSION_ID" "$_mb_co" "$_mb_pr" "$_mb_tk" trusted || true
fi

if [ "$NO_RECONCILE" -eq 1 ]; then
  exit 0
fi

[ -n "$SESSION_ID" ] || exit 0

# shellcheck source=lib/work-mesh-enqueue.sh
. "$ROOT/core/scripts/lib/work-mesh-enqueue.sh" 2>/dev/null || true

HARNESS="${HQ_HARNESS:-${HQ_WORK_MESH_HARNESS:-claude-code}}"
case "$HARNESS" in
  claude|Claude|ClaudeCode) HARNESS=claude-code ;;
  Codex) HARNESS=codex ;;
  Grok) HARNESS=grok ;;
esac
ADAPTER="${HQ_ADAPTER_CONTRACT_VERSION:-1.0.0}"

if command -v work_mesh_ulid >/dev/null 2>&1; then
  work_mesh_ulid >/dev/null; CLIENT_OP=$REPLY
else
  CLIENT_OP="cop_$(date +%s)_$$"
fi

json_quote() {
  if command -v work_mesh_json_quote >/dev/null 2>&1; then
    work_mesh_json_quote "$1"; printf '%s' "$REPLY"
    return 0
  fi
  if command -v jq >/dev/null 2>&1; then
    jq -n --arg s "$1" '$s'
    return 0
  fi
  # bash-only fallback (hooks-no-python)
  local s=$1
  s=${s//'\'/'\\'}
  s=${s//'"'/'\"'}
  s=${s//$'\n'/'\n'}
  s=${s//$'\r'/'\r'}
  s=${s//$'\t'/'\t'}
  printf '"%s"' "$s"
}

_q_sid="$(json_quote "$SESSION_ID")"
_q_har="$(json_quote "$HARNESS")"
_q_ad="$(json_quote "$ADAPTER")"
_q_op="$(json_quote "$CLIENT_OP")"
_q_cwd="$(json_quote "${PWD:-}")"
_q_root="$(json_quote "$ROOT")"

OBS='{"contractVersion":1,"clientOperationId":'"$_q_op"',"identity":{"sessionId":'"$_q_sid"',"harness":'"$_q_har"',"adapterVersion":'"$_q_ad"'},"cwd":'"$_q_cwd"',"hqRoot":'"$_q_root"
if [ -n "$COMPANY" ] || [ -n "$PROJECT" ] || [ -n "$TASK" ]; then
  OBS+=',"trustedContext":{'
  _first=1
  if [ -n "$COMPANY" ]; then
    OBS+='"companySlug":'"$(json_quote "$COMPANY")"
    _first=0
  fi
  if [ -n "$PROJECT" ]; then
    [ "$_first" -eq 1 ] || OBS+=','
    OBS+='"project":'"$(json_quote "$PROJECT")"
    if [ "$SESSION_TRUSTED" -eq 1 ]; then
      OBS+=',"authority":"trusted"'
    fi
    _first=0
  fi
  if [ -n "$TASK" ]; then
    [ "$_first" -eq 1 ] || OBS+=','
    OBS+='"task":'"$(json_quote "$TASK")"
  fi
  OBS+='}'
fi
OBS+='}'

# Observations live under the HQ root's workspace/, not the system temp folder
# (on Windows that is the user's Temp, which nothing cleans). The SessionStart
# hook's sweep removes any that a crashed run leaves behind.
WM_TMP_ROOT="$ROOT/workspace/tmp/work-mesh"
OBS_DIR="$WM_TMP_ROOT/obs"
mkdir -p -- "$OBS_DIR" 2>/dev/null || true
chmod 700 -- "$WM_TMP_ROOT" "$OBS_DIR" 2>/dev/null || true
OBS_FILE="$OBS_DIR/$SESSION_ID.bind.$$.json"
printf '%s\n' "$OBS" >"$OBS_FILE"

if [ -n "${HQ_WORK_MESH_RECONCILE_LOG:-}" ]; then
  printf 'reconcile-trusted %s\n' "$OBS_FILE" >>"$HQ_WORK_MESH_RECONCILE_LOG" 2>/dev/null || true
fi

if [ "${HQ_WORK_MESH_RECONCILE_STUB:-}" = "1" ]; then
  exit 0
fi

HQ_BIN="$(command -v hq 2>/dev/null || true)"
if [ -z "$HQ_BIN" ]; then
  printf '%s\n' 'Work Mesh reconcile skipped: hq CLI not found on PATH.' >&2
  rm -f -- "$OBS_FILE" 2>/dev/null || true
else
  flag_reader="$ROOT/core/scripts/setup-path-flag.cjs"
  daemon_warning_enabled=false
  if [[ -n "${HQ_FLAGS_API_URL:-}" \
    && "${HQ_COMPANY_UID:-}" =~ ^cmp_[A-Za-z0-9]{3,128}$ ]] \
    && command -v node >/dev/null 2>&1 && [[ -f "$flag_reader" ]]; then
    daemon_warning_enabled="$(HQ_CLI_BIN="$HQ_BIN" node "$flag_reader" --key hooks.work-mesh-daemon-not-loaded-warning --default false --require-company-uid --context 'HQ work mesh daemon warning')" || daemon_warning_enabled=false
  fi
  if [ "$daemon_warning_enabled" = "true" ]; then
    # Status only reads the installed service and its live state. Keep this hook
    # bounded, and fail quiet when the CLI or service manager cannot answer.
    daemon_status_file="$(mktemp "$OBS_DIR/daemon-status.XXXXXX" 2>/dev/null)" || daemon_status_file=""
    if [ -n "$daemon_status_file" ]; then
      HQ_NO_UPDATE_CHECK=1 "$HQ_BIN" mesh daemon status --json >"$daemon_status_file" 2>/dev/null &
      daemon_status_pid=$!
      ( sleep 2; kill "$daemon_status_pid" 2>/dev/null || true ) &
      daemon_status_watchdog=$!
      daemon_status_rc=0
      wait "$daemon_status_pid" || daemon_status_rc=$?
      kill "$daemon_status_watchdog" 2>/dev/null || true
      wait "$daemon_status_watchdog" 2>/dev/null || true
      if [ "$daemon_status_rc" -eq 0 ] && command -v jq >/dev/null 2>&1 && \
        jq -e '(.ok == true) and (.running == false) and (.message | type == "string" and contains("installed ("))' \
          "$daemon_status_file" >/dev/null 2>&1; then
        printf '%s\n' 'Work Mesh daemon is installed but not loaded; start it with: hq daemon install' >&2
      fi
      rm -f "$daemon_status_file" 2>/dev/null || true
    fi
  fi
  if [ -f "$OBS_FILE" ]; then
    # The reconcile is the observation's only reader; remove it when it exits.
    nohup bash -c '"$1" mesh context reconcile --observation-file "$2" --machine; rm -f -- "$2"' \
      _ "$HQ_BIN" "$OBS_FILE" >/dev/null 2>&1 </dev/null &
    disown 2>/dev/null || true
  fi
fi
exit 0
