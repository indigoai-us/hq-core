#!/bin/bash
# Hosts like Claude Code export BASH_ENV to a user profile; each non-interactive
# bash on the hook path then pays nvm (~1-11s). Measured 2026-09-21 macOS:
# adapter 18-32s, bridge 28s, master-hook 4.5s; with BASH_ENV=/dev/null: 4.0s / 3.5s.
export BASH_ENV=/dev/null
# hq-codex-hook-adapter.sh - route Codex lifecycle hooks through HQ's
# existing .claude/hooks gate.
#
# Codex and Claude Code use similar hook event names, but Codex reports file
# edits through apply_patch. This adapter normalizes Codex payloads into the
# Claude-shaped JSON expected by existing HQ hooks, preserving one canonical
# policy implementation.

set -uo pipefail

# Operator switch HQ_CODEX_LAUNCH_FAIL_OPEN=1, read once from the environment
# Codex started this adapter with, before any library is sourced, so nothing
# the adapter loads can turn it on. See launch_fail_closed_status.
HQ_CODEX_ADAPTER_LAUNCH_FAIL_OPEN=0
[ "${HQ_CODEX_LAUNCH_FAIL_OPEN:-}" = "1" ] && HQ_CODEX_ADAPTER_LAUNCH_FAIL_OPEN=1
readonly HQ_CODEX_ADAPTER_LAUNCH_FAIL_OPEN

INPUT="$(cat 2>/dev/null || echo '{}')"
# The payload exactly as Codex sent it (trailing newlines dropped), before the
# session stamp below changes it: the native-answer mark is keyed on it.
HQ_CODEX_RAW_INPUT="$INPUT"

# jq.exe on Windows writes CRLF line ends in -r output. Strip CR only there,
# so other hosts pass values through unchanged.
case "${OSTYPE:-}" in
  msys* | cygwin*)
    json_get() {
      local expr="$1"
      printf '%s' "$INPUT" | jq -r "$expr" 2>/dev/null | tr -d '\r' || true
    }
    ;;
  *)
    json_get() {
      local expr="$1"
      printf '%s' "$INPUT" | jq -r "$expr" 2>/dev/null || true
    }
    ;;
esac

HOOK_EVENT="$(json_get '.hook_event_name // empty')"
TOOL_NAME="$(json_get '.tool_name // empty')"
CWD="$(json_get '.cwd // empty')"
[ -z "$CWD" ] && CWD="$(pwd)"

# Session identity: inject-policy-on-trigger dedupes per session_id; a payload
# without one falls into the shared, persistent default.txt ledger, so a policy
# fires once per MACHINE instead of once per session. When Codex's event lacks
# a session field, synthesize one from the invoking process ($PPID is the Codex
# process for this session - stable across its events, distinct across
# sessions) and stamp it into the payload every hook sees.
#
# $PPID is the LAST resort: Codex tool and hook processes do not always share a
# parent, and a drifting key silently defeats every per-session debounce and
# counter downstream (checkpoint nudges, journal reminders). Prefer any real
# Codex-supplied thread/session identifier first.
SESSION_ID="$(json_get '.session_id // .sessionId // .conversation_id // .conversationId // .thread_id // .threadId // empty')"
if [ -z "$SESSION_ID" ]; then
  SESSION_ID="codex-${CODEX_SESSION_ID:-${CODEX_THREAD_ID:-${CODEX_CONVERSATION_ID:-$PPID}}}"
  INPUT="$(printf '%s' "$INPUT" | jq --arg sid "$SESSION_ID" '. + {session_id: $sid}' 2>/dev/null || printf '%s' "$INPUT")"
fi

# Resolve the HQ root deterministically from this adapter's own location.
# The adapter always lives at <HQ_ROOT>/.codex/hooks/hq-codex-hook-adapter.sh,
# so two levels up is the HQ root regardless of where Codex runs the command.
#
# DEV-1765: do NOT derive HQ_ROOT from `git -C "$CWD" rev-parse --show-toplevel`.
# Every working repo is nested under the HQ root (repos/*, companies/*/knowledge),
# so when Codex's cwd is inside one of those, that command collapses HQ_ROOT to
# the NESTED repo. The gate then resolves to a path with no hook-gate.sh and the
# adapter exits 0 - silently bypassing EVERY Codex PreToolUse protection (the
# git-mutation guard, detect-secrets, core-write blocks, ...). A `cd <hq-root> &&
# git push` issued from a nested-repo cwd thus reached the remote unblocked under
# Codex while Claude blocked it. Self-location is immune to cwd.
self_src="${BASH_SOURCE[0]:-$0}"
self_dir="$(cd "$(dirname "$self_src")" 2>/dev/null && pwd -P || true)"
HQ_ROOT=""
if [ -n "$self_dir" ]; then
  cand="$(cd "$self_dir/../.." 2>/dev/null && pwd -P || true)"
  if [ -n "$cand" ] && [ -f "$cand/.claude/hooks/hook-gate.sh" ]; then
    HQ_ROOT="$cand"
  else
    cand="$(cd "$self_dir/../../../../../../.." 2>/dev/null && pwd -P || true)"
    [ -n "$cand" ] && [ -f "$cand/.claude/hooks/hook-gate.sh" ] && HQ_ROOT="$cand"
  fi
fi
# Fallback only if self-location did not yield a valid HQ root (e.g. adapter run
# from an unexpected path): prefer the cwd's git toplevel, then cwd itself.
if [ -z "$HQ_ROOT" ]; then
  HQ_ROOT="$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$CWD")"
fi
HOOK_DIR="$HQ_ROOT/.claude/hooks"
GATE="$HOOK_DIR/hook-gate.sh"

# Load diagnostics before checking the gate so a damaged HQ install is visible.
if [ -n "$HQ_ROOT" ]; then
  CLAUDE_PROJECT_DIR="$HQ_ROOT"
  HQ_CHECKPOINT_RUNTIME=codex
  HQ_WORK_MESH_HARNESS=codex
  HQ_HARNESS=codex
  export HQ_ROOT CLAUDE_PROJECT_DIR HQ_CHECKPOINT_RUNTIME HQ_WORK_MESH_HARNESS HQ_HARNESS
  # run_master_hook sets this for one master-hook process; never inherited.
  unset HQ_ADAPTER_SCOPE_AUTHORIZER_RAN
  . "$HQ_ROOT/core/scripts/hook-lib.sh" 2>/dev/null || true
  # Single-source dispatch: read .claude/settings.json live so Codex runs
  # exactly the hooks Claude runs (hqad_iter_settings / hqad_mode_for).
  . "$HQ_ROOT/core/scripts/lib/hook-adapter-core.sh" 2>/dev/null || true
  # Share the existing profile gate in-process so each registry hook does not
  # start another hook-gate.sh process.
  . "$GATE" --lib 2>/dev/null || true
  export HQAD_EVENT_SESSION_ID="$SESSION_ID"
fi

if [ -z "$HQ_ROOT" ] || [ ! -d "$HOOK_DIR" ] || [ ! -f "$GATE" ]; then
  if [ -n "$HQ_ROOT" ] && command -v hq_hook_launch_warning_text >/dev/null 2>&1; then
    warning="$(hq_hook_launch_warning_text \
      "$INPUT" "$HQ_ROOT" "advisory" "hook gate" "hook-gate" "$GATE" \
      "file is missing under HQ_ROOT")"
    [ -n "$warning" ] && printf '%s\n' "$warning" >&2
  fi
  exit 0
fi

# Native answer (hq-core-rust US-021 c4). With core.next on, `hq reindex`
# switches a Codex event to the native engine through the user-scope
# hooks.json. Inside an HQ root Codex still runs this adapter from the tracked
# .codex/config.toml for the same event, at the same time and with the same
# payload. Both used to run the whole event, and the two policy injectors
# shared one session ledger, so the model got two partial sets of reminders
# and every other hook of the event ran twice.
#
# The engine now marks each Codex event it answers, just before its answer
# goes out (hq-cli `host::answered`): a file in
# ${HQ_HOOK_STATE_DIR:-~/.hq/state/hq-hook}/codex-answered/ named
#   sha256("hq-codex-answered-v2\n<root>\n<session>\n<Event>\n" + sha256hex(payload))
# where <root> is the HQ root's real path (the engine's --hq-root with every
# link resolved; here `pwd -P` of HQ_ROOT), so an answer for one HQ root
# never makes another root's adapter stand aside, <session> is the payload's first session field (the ones read below,
# in that order) and payload is the exact text Codex sent, trailing newlines
# dropped. The adapter stands aside (exit 0, no output) only when that mark,
# written in the last MARK_MAX_AGE seconds, appears within
# HQ_CODEX_NATIVE_WAIT_MS. It consumes the mark. Nothing else is read to
# decide, and no hooks.json is inspected. An engine that is not registered,
# not trusted, turned off in Codex, crashed, timed out or gave no verdict
# writes no mark, so the adapter answers as before: it never fails open.
#
# The wait defaults to 4000 ms. Measured on a Mac Studio (release engine, 20
# runs per event, time from start to mark): SessionStart 1560 ms median,
# 2620 ms max; UserPromptSubmit 25 ms median, 370 ms on a cold first run;
# PostToolUse and Stop under 25 ms. Codex runs both hooks at once and waits
# for both, so when the engine answers the wait costs about one 20 ms poll.
# It is paid in full only when the engine writes no mark. A mark later than
# the wait means both answer, as before this change, never neither. Each
# event's wait is also capped to fit its Codex timeout (codex_native_wait_cap_ms
# below); SessionEnd waits at most 300 ms.
#
# The wait runs only for an event the engine has answered on this account in
# the last week (its `event-<Event>` hint beside the marks), so events left
# on the shell, and machines without the engine, pay nothing.
#
# It answers as before, with no wait, when:
# - it was started with arguments: the engine's own hand-back to this adapter
#   (kill switch, `bash adapter <Event>`) passes the event, Codex passes none;
# - a kill switch is set (HQ_CORE_NEXT or HQ_HOOK_ENGINE off, or
#   ~/.hq/state/core-next.off, ~/.hq/hook-engine.off): the engine then hands
#   the event back;
# - on Windows (msys/cygwin), where reindex keeps shell registrations;
# - HQ_CODEX_NATIVE_STEP_ASIDE=0.
HQ_CODEX_NATIVE_MARK_MAX_AGE=10
HQ_CODEX_NATIVE_HINT_MAX_AGE=604800
codex_sha256() {
  local out
  if command -v sha256sum >/dev/null 2>&1; then
    out="$(sha256sum 2>/dev/null)" || return 1
  elif command -v openssl >/dev/null 2>&1; then
    out="$(openssl dgst -sha256 -r 2>/dev/null)" || return 1
  elif command -v shasum >/dev/null 2>&1; then
    out="$(shasum -a 256 2>/dev/null)" || return 1
  else
    return 1
  fi
  out="${out%% *}"
  [[ "$out" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s' "$out"
}
# The longest wait for each event. Codex kills a hook at the event's timeout
# in .codex/config.toml, and a killed adapter leaves the event unanswered, so
# the wait plus the adapter's own answer must end at least 1 s before it:
#   cap = timeout - 1 s margin - the shell answer's budget.
# Events with timeout = 30: 30 s - 1 s - 19 s budget = 10 s cap. The slowest
# shell answer measured on a Mac Studio fixture was SessionStart at 10 s.
# SessionEnd has timeout = 3: 3 s - 1 s - 1.7 s budget (2.5 times the 670 ms
# the shell answer took on the Mac Studio) = 300 ms cap. The engine marks
# SessionEnd within 18 ms there, so 300 ms still catches it.
# core/scripts/tests/codex-adapter-native-steps-aside.test.sh checks this table
# against the timeouts in .codex/config.toml.
codex_native_wait_cap_ms() { # <event>
  case "$1" in
    SessionEnd) printf '300' ;;
    *) printf '10000' ;;
  esac
}
codex_native_answered() { # <event> <argc> <raw payload>
  local event="$1" argc="$2" raw="$3" value state marks hint now stamp sid digest key mark root_real
  local wait_ms cap_ms
  [ "$argc" -eq 0 ] || return 1
  [ -n "$event" ] || return 1
  case "$event" in *[!A-Za-z]*) return 1 ;; esac
  [ "${HQ_CODEX_NATIVE_STEP_ASIDE:-1}" != "0" ] || return 1
  case "${OSTYPE:-}" in msys* | cygwin* | win32*) return 1 ;; esac
  for value in "${HQ_CORE_NEXT:-}" "${HQ_HOOK_ENGINE:-}"; do
    case "$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')" in
      off | 0 | false | no) return 1 ;;
    esac
  done
  if [ -n "${HOME:-}" ]; then
    [ -e "$HOME/.hq/state/core-next.off" ] && return 1
    [ -e "$HOME/.hq/hook-engine.off" ] && return 1
  fi
  state="${HQ_HOOK_STATE_DIR:-}"
  [ -n "$state" ] || state="${HOME:+$HOME/.hq/state/hq-hook}"
  case "$state" in /*) ;; *) return 1 ;; esac
  marks="$state/codex-answered"
  hint="$marks/event-$event"
  [ -f "$hint" ] && [ ! -L "$hint" ] || return 1
  now="$(date +%s 2>/dev/null)" || return 1
  stamp="$(head -c 32 "$hint" 2>/dev/null | tr -dc '0-9')"
  [ -n "$stamp" ] && [ $((now - stamp)) -le "$HQ_CODEX_NATIVE_HINT_MAX_AGE" ] || return 1
  sid="$(printf '%s' "$raw" | jq -r '[.session_id, .sessionId, .conversation_id, .conversationId, .thread_id, .threadId] | map(select(type == "string" and . != "")) | .[0] // ""' 2>/dev/null)" || sid=""
  # This adapter's HQ root, every link resolved, as the engine's canonical
  # --hq-root: a mark for another HQ root never matches (review R13).
  root_real="$(cd "$HQ_ROOT" 2>/dev/null && pwd -P)" || return 1
  case "$root_real" in /*) ;; *) return 1 ;; esac
  digest="$(printf '%s' "$raw" | codex_sha256)" || return 1
  key="$(printf 'hq-codex-answered-v2\n%s\n%s\n%s\n%s' "$root_real" "$sid" "$event" "$digest" | codex_sha256)" || return 1
  mark="$marks/$key"
  wait_ms="${HQ_CODEX_NATIVE_WAIT_MS:-4000}"
  case "$wait_ms" in '' | *[!0-9]*) wait_ms=4000 ;; esac
  cap_ms="$(codex_native_wait_cap_ms "$event")"
  [ "$wait_ms" -le "$cap_ms" ] || wait_ms="$cap_ms"
  # Poll on a real clock: a shell loop that counts its sleeps runs long,
  # since each round also pays for starting `sleep` (a 10 s count took 17.9 s
  # on a Mac Studio). Without perl there is one look and no wait.
  if [ ! -f "$mark" ] && [ "$wait_ms" -gt 0 ] && command -v perl >/dev/null 2>&1; then
    [ -z "${HQ_HOOK_TRACE:-}" ] || printf 'hq-codex-hook-adapter: %s waiting up to %s ms for the native mark\n' "$event" "$wait_ms" >&2
    LC_ALL=C perl -MTime::HiRes=time,sleep -e '
      my ($file, $ms) = @ARGV;
      my $end = time + $ms / 1000;
      until (-f $file) { exit 1 if time >= $end; sleep 0.02; }
      exit 0;' "$mark" "$wait_ms" 2>/dev/null || return 1
  fi
  [ -f "$mark" ] && [ ! -L "$mark" ] || return 1
  now="$(date +%s 2>/dev/null)" || return 1
  stamp="$(head -c 32 "$mark" 2>/dev/null | tr -dc '0-9')"
  if [ -n "$stamp" ] && [ $((now - stamp)) -le "$HQ_CODEX_NATIVE_MARK_MAX_AGE" ] && [ $((stamp - now)) -le 2 ]; then
    rm -f "$mark" 2>/dev/null
    return 0
  fi
  return 1
}
if codex_native_answered "$HOOK_EVENT" "$#" "$HQ_CODEX_RAW_INPUT"; then
  [ -z "${HQ_HOOK_TRACE:-}" ] || printf 'hq-codex-hook-adapter: %s was answered by the native engine; standing aside\n' "$HOOK_EVENT" >&2
  exit 0
fi

# Shared python-free primitives (hq_normpath fallback in normalize_path).

STDOUT_ACCUM=""
STDOUT_CHUNKS=()
DIAG_ACCUM=""
STOP_BLOCK_REASON=""
PRE_TOOL_BLOCK_REASON=""

# Return the control object from a hook's stdout. A direct hook commonly emits
# one JSON document, while master-hook may emit plain context followed by one
# compact JSON result from a company/personal guard. Codex must honor that
# trailing result even though the combined stream is not itself valid JSON.
control_json_object() {
  local text="$1" parsed
  parsed="$(printf '%s' "$text" | jq -c 'select(type == "object")' 2>/dev/null || true)"
  if [ -z "$parsed" ]; then
    parsed="$(printf '%s\n' "$text" \
      | jq -Rrc 'fromjson? | select(type == "object")' 2>/dev/null \
      | tail -1)"
  fi
  printf '%s' "$parsed"
}

append_stdout() {
  local text="$1"
  [ -z "$text" ] && return 0
  if [ "$HOOK_EVENT" = "Stop" ]; then
    local block_reason control_json
    control_json="$(control_json_object "$text")"
    block_reason="$(printf '%s' "$control_json" | jq -r '
      if .decision == "block" and ((.reason? | type) == "string")
      then .reason
      else empty
      end
    ' 2>/dev/null || true)"
    [ -n "$block_reason" ] && STOP_BLOCK_REASON="$block_reason"
  fi
  if [ "$HOOK_EVENT" = "PreToolUse" ]; then
    local deny_reason control_json
    control_json="$(control_json_object "$text")"
    deny_reason="$(printf '%s' "$control_json" | jq -r '
      if (
        .decision == "block"
        or .permissionDecision == "deny"
        or .hookSpecificOutput.permissionDecision == "deny"
      ) then
        .reason
        // .permissionDecisionReason
        // .hookSpecificOutput.permissionDecisionReason
        // "Tool use denied by hook."
      else empty
      end
    ' 2>/dev/null || true)"
    [ -n "$deny_reason" ] && PRE_TOOL_BLOCK_REASON="$deny_reason"
  fi
  STDOUT_CHUNKS+=("$text")
  if [ -z "$STDOUT_ACCUM" ]; then
    STDOUT_ACCUM="$text"
  else
    STDOUT_ACCUM="${STDOUT_ACCUM}
${text}"
  fi
}

# Codex parses a hook's stdout as ONE JSON document whenever it starts with
# "{", and rejects the whole thing if anything trails the object. HQ's child
# hooks are a mix of shapes: auto-session-project emits a Claude-style
# {"hookSpecificOutput": {"additionalContext": "..."}} object, while
# inject-policy-on-trigger emits bare text. Concatenating them produced
# JSON-then-text, so Codex failed the event ("UserPromptSubmit Failed") and
# dropped BOTH payloads — no session-project context and no policy reminders
# ever reached a Codex session. Flatten every chunk to its plain-text context
# so the caller can wrap the result in exactly one object.
context_text() {
  local chunk extracted out=""
  for chunk in ${STDOUT_CHUNKS[@]+"${STDOUT_CHUNKS[@]}"}; do
    extracted=""
    case "$chunk" in
      '{'*)
        extracted="$(printf '%s' "$chunk" | jq -r '
          .hookSpecificOutput.additionalContext
          // .additionalContext
          // .systemMessage
          // empty
        ' 2>/dev/null || true)"
        ;;
    esac
    # Not JSON, or JSON carrying no context field: pass the chunk through as-is.
    [ -z "$extracted" ] && extracted="$chunk"
    if [ -z "$out" ]; then
      out="$extracted"
    else
      out="${out}
${extracted}"
    fi
  done
  printf '%s' "$out"
}

append_diag() {
  local text="$1"
  [ -z "$text" ] && return 0
  if [ -z "$DIAG_ACCUM" ]; then
    DIAG_ACCUM="$text"
  else
    DIAG_ACCUM="${DIAG_ACCUM}
${text}"
  fi
}

compact_diag() {
  if command -v hq_text_compact >/dev/null 2>&1; then
    hq_text_compact 420 "$1"
  else
    printf '%s' "$1"
  fi
}

emit_diag() {
  [ -z "$DIAG_ACCUM" ] && return 0
  if command -v hq_text_compact >/dev/null 2>&1; then
    printf '%s\n' "$(hq_text_compact 420 "$DIAG_ACCUM")" >&2
  else
    printf '%s\n' "$DIAG_ACCUM" >&2
  fi
}

# A blocking PreToolUse guard that cannot be launched must deny the tool call.
# Codex treats any exit other than 2 as a non-blocking error, so passing the
# launch error (126 or 127) through let the call run with no guard.
# hq-codex-hook.cmd already maps this case to exit 2 on Windows.
#
# Only launch failures are mapped, not a guard that ran and exited 126 or 127
# itself. A launch failure is: hq_launch_shell_path set HQ_HOOK_LAST_CAUSE; or
# the status is 126/127 and the file is not readable (hq_launch_shell_path
# adds u+x to an unreadable file and the exec then fails with no cause set);
# or the status is 126/127 and hook-lib is absent, so the bare gate fallback
# launched the file. Other events keep their exit status.
# HQ_CODEX_LAUNCH_FAIL_OPEN=1 in the adapter's own environment restores the
# old pass-through for launch failures only, while a damaged install is
# repaired (owner decision). It never passes a guard that
# ran: a safety guard's exit 1, signal death, or a 126/127 that is not a
# launch failure still blocks in run_hook.
is_launch_failure() {
  local status="$1" path="$2"
  [ "${HOOK_EVENT:-}" = "PreToolUse" ] || return 1
  case "$status" in
    126|127)
      if [ -n "${HQ_HOOK_LAST_CAUSE:-}" ] || [ ! -r "$path" ] \
        || ! command -v hq_launch_shell_path >/dev/null 2>&1; then
        return 0
      fi
      ;;
  esac
  return 1
}

launch_fail_closed_status() {
  local status="$1" label="$2" path="$3" launch_failed=0
  if [ "$HQ_CODEX_ADAPTER_LAUNCH_FAIL_OPEN" != "1" ] && is_launch_failure "$status" "$path"; then
    launch_failed=1
  fi
  if [ "$launch_failed" -eq 1 ]; then
    printf "HQ blocked this tool call: guard '%s' could not be launched (exit %s). Repair the install with 'hq rescue' or /update-hq. To let tool calls through until then, set HQ_CODEX_LAUNCH_FAIL_OPEN=1.\n" "$label" "$status" >&2
    printf '2'
    return 0
  fi
  printf '%s' "$status"
}

run_hook() {
  local hook_id="$1"
  local script="$2"
  local payload="$3"
  local mode="${4:-blocking}"
  shift 4 2>/dev/null || shift $#
  local extra=("$@")

  local out err status out_text err_text warning
  out="$(mktemp)"
  err="$(mktemp)"
  status=0
  warning=""

  if command -v hqad_launch_registered_hook >/dev/null 2>&1; then
    # HQAD_HOOK_MODE lets the launcher cap advisory hooks (never guards).
    HQAD_HOOK_MODE="$mode" hqad_launch_registered_hook "$HQ_ROOT" "$HOOK_EVENT" "$payload" "$hook_id" "$script" ${extra[@]+"${extra[@]}"} >"$out" 2>"$err" || status=$?
    if [ -n "${HQ_HOOK_LAST_CAUSE:-}" ] && command -v hq_hook_launch_warning_text >/dev/null 2>&1; then
      warning="$(hq_hook_launch_warning_text \
        "$payload" \
        "$HQ_ROOT" \
        "$mode" \
        "hook" \
        "$hook_id" \
        "$script" \
        "$HQ_HOOK_LAST_CAUSE")"
    fi
  else
    printf '%s' "$payload" | bash "$GATE" "$hook_id" "$script" ${extra[@]+"${extra[@]}"} >"$out" 2>"$err" || status=$?
  fi

  out_text="$(cat "$out" 2>/dev/null || true)"
  err_text="$(cat "$err" 2>/dev/null || true)"
  append_stdout "$out_text"
  rm -f "$out" "$err"

  if [ "$status" -eq 0 ]; then
    return 0
  fi

  if [ "$mode" = "advisory" ]; then
    [ -n "$warning" ] && append_diag "$warning"
    if [ -n "$err_text" ]; then
      append_diag "$(compact_diag "$err_text")"
    elif [ -z "$warning" ]; then
      append_diag "WARNING: advisory hook '$hook_id' exited $status; continuing."
    fi
    return 0
  fi

  emit_diag
  [ -n "$warning" ] && printf '%s\n' "$warning" >&2
  if [ -n "$err_text" ]; then
    printf '%s\n' "$err_text" >&2
  elif [ -z "$warning" ]; then
    printf "Hook '%s' exited %s.\n" "$hook_id" "$status" >&2
  fi
  # The operator switch passes a guard that could not be launched; it is
  # checked before launch_fail_closed_status so the same launch test decides.
  local launch_fail_open=0
  if [ "$HQ_CODEX_ADAPTER_LAUNCH_FAIL_OPEN" = "1" ] && is_launch_failure "$status" "$script"; then
    launch_fail_open=1
  fi
  status="$(launch_fail_closed_status "$status" "$hook_id" "$script")"
  # A safety guard (registry "safety": true) allows only with exit 0. Codex
  # treats any exit but 2 as a non-blocking error, so a guard that crashed
  # (139 for SIGSEGV), exited 1 on an internal error, or ended with any other
  # code would let the call run unchecked. Block it with master-hook's reason.
  # The one exception is a launch failure under HQ_CODEX_LAUNCH_FAIL_OPEN=1.
  if [ "$status" != "2" ] && [ "$launch_fail_open" -eq 0 ] \
    && [ "${HOOK_EVENT:-}" = "PreToolUse" ] \
    && command -v hqad_is_safety_hook >/dev/null 2>&1 \
    && hqad_is_safety_hook "$HQ_ROOT" "$HOOK_EVENT" "$hook_id"; then
    hqad_safety_block_reason "$hook_id" "$status" >&2
    exit 2
  fi
  exit "$status"
}

run_script() {
  local script="$1"
  local payload="$2"
  local mode="${3:-advisory}"

  local out err status out_text err_text warning label
  out="$(mktemp)"
  err="$(mktemp)"
  label="$(basename "$script")"
  status=0
  warning=""

  if command -v hq_launch_shell_path >/dev/null 2>&1; then
    hq_launch_shell_path "$HQ_ROOT" "$script" "$payload" >"$out" 2>"$err" || status=$?
    if [ -n "${HQ_HOOK_LAST_CAUSE:-}" ] && command -v hq_hook_launch_warning_text >/dev/null 2>&1; then
      warning="$(hq_hook_launch_warning_text \
        "$payload" \
        "$HQ_ROOT" \
        "$mode" \
        "script" \
        "$label" \
        "$script" \
        "$HQ_HOOK_LAST_CAUSE")"
    fi
  else
    # PIPESTATUS[1]: a hook that exits before reading stdin kills the payload
    # writer with SIGPIPE, and `pipefail` would report that 141 as the hook's
    # own status. Same contract as hq_launch_shell_path above.
    printf '%s' "$payload" | "$script" >"$out" 2>"$err"
    status=${PIPESTATUS[1]}
  fi

  out_text="$(cat "$out" 2>/dev/null || true)"
  err_text="$(cat "$err" 2>/dev/null || true)"
  append_stdout "$out_text"
  rm -f "$out" "$err"

  if [ "$status" -eq 0 ]; then
    return 0
  fi

  if [ "$mode" = "advisory" ]; then
    [ -n "$warning" ] && append_diag "$warning"
    if [ -n "$err_text" ]; then
      append_diag "$(compact_diag "$err_text")"
    elif [ -z "$warning" ]; then
      append_diag "WARNING: advisory script '$label' exited $status; continuing."
    fi
    return 0
  fi

  emit_diag
  [ -n "$warning" ] && printf '%s\n' "$warning" >&2
  if [ -n "$err_text" ]; then
    printf '%s\n' "$err_text" >&2
  elif [ -z "$warning" ]; then
    printf "Script '%s' exited %s.\n" "$label" "$status" >&2
  fi
  exit "$(launch_fail_closed_status "$status" "$label" "$script")"
}

# Run master-hook.sh (the company/personal/pack fan-out) for an event. Not
# gate-wrapped; master-hook resolves the active company from session meta and
# fan-outs to core/personal/pack/company hooks. Advisory except on PreToolUse,
# where a company guard's non-zero exit must deny the tool.
run_master_hook() {
  local event_arg="$1" payload="$2" mode="${3:-advisory}"
  local script="$HQ_ROOT/core/scripts/tests/fixtures/us027-retired/.claude/hooks/master-hook.sh"
  [ -f "$script" ] || script="$HOOK_DIR/master-hook.sh"
  [ -f "$script" ] || return 0

  local scope_marker="${4:-}"
  local out err status out_text err_text
  out="$(mktemp)"; err="$(mktemp)"; status=0
  # scope_marker is set only when this adapter ran mandatory-scope-authorizer
  # for this PreToolUse. master-hook then skips the hqd policy.check, which
  # would run the same authorizer again. Only this master-hook process gets it.
  printf '%s' "$payload" | HQ_ADAPTER_SCOPE_AUTHORIZER_RAN="$scope_marker" bash "$script" "$event_arg" >"$out" 2>"$err" || status=$?
  out_text="$(cat "$out" 2>/dev/null || true)"
  err_text="$(cat "$err" 2>/dev/null || true)"
  append_stdout "$out_text"
  rm -f "$out" "$err"

  [ "$status" -eq 0 ] && return 0
  if [ "$mode" = "advisory" ]; then
    [ -n "$err_text" ] && append_diag "$(compact_diag "$err_text")"
    return 0
  fi
  emit_diag
  [ -n "$err_text" ] && printf '%s\n' "$err_text" >&2
  if [ ! -r "$script" ]; then
    exit "$(HQ_HOOK_LAST_CAUSE="master-hook.sh is not readable" launch_fail_closed_status "$status" "master-hook" "$script")"
  fi
  exit "$status"
}

# Dispatch every settings.json-registered hook for (event, canonical tools)
# through this adapter's protocol handlers. Reading settings.json live is what
# keeps Codex in lockstep with Claude (single-source dispatch). `tools` is a
# space-separated set of canonical tool names ("ANY" for non-tool events);
# records are de-duplicated across the set so an apply_patch (Edit+Write) does
# not double-run a shared hook.
dispatch_settings_hooks() {
  local event="$1" tools="$2" payload="$3" skip_master="${4:-}"
  command -v hqad_iter_settings >/dev/null 2>&1 || return 0
  local tool kind a b rest key mode seen="|" scope_ran=0 scope_marker
  for tool in $tools; do
    while IFS=$'\t' read -r kind a b rest; do
      [ -n "$kind" ] || continue
      key="$kind:$a:$b:$rest"
      case "$seen" in *"|$key|"*) continue ;; esac
      seen="$seen$key|"
      case "$kind" in
        gate)
          mode="$(hqad_mode_for "$event" "$b")"
          # hqad_launch_registered_hook sets HQAD_CHILD_RC only when it
          # launched the script, so a profile opt-out or the hook-gate.sh
          # fallback never counts as a run of the scope authorizer.
          HQAD_CHILD_RC=""
          if [ -n "$rest" ]; then
            # shellcheck disable=SC2086
            run_hook "$a" "$b" "$payload" "$mode" $rest
          else
            run_hook "$a" "$b" "$payload" "$mode"
          fi
          if [ "$event" = "PreToolUse" ] && [ "$a" = "mandatory-scope-authorizer" ] \
            && [ "$mode" = "blocking" ] && [ "${HQAD_CHILD_RC:-}" = "0" ]; then
            scope_ran=1
          fi
          ;;
        missing)
          # A PreToolUse safety guard whose script is missing (see
          # hqad_iter_registry) blocks with a repair message, like
          # master-hook. HQ_CODEX_LAUNCH_FAIL_OPEN does not pass it.
          emit_diag
          hqad_missing_safety_reason "$a" >&2
          exit 2
          ;;
        master)
          [ -n "$skip_master" ] && continue
          scope_marker=""
          if [ "$event" = "PreToolUse" ] && [ "$scope_ran" -eq 1 ]; then
            scope_marker="PreToolUse:$$"
          fi
          run_master_hook "$a" "$payload" "$(hqad_mode_for "$event" "")" "$scope_marker"
          ;;
        script)
          run_script "$a" "$payload" "advisory"
          ;;
      esac
    done < <(hqad_iter_settings "$event" "$tool" "$payload")
  done
}

# Collect edit-target paths from an apply_patch/Edit/Write payload: explicit
# file_path/path fields plus "*** Add/Update/Delete File:" and "*** Move to:"
# markers inside the patch text. jq+sed+awk - python-free (hooks-no-python).
patch_paths() {
  {
    printf '%s' "$INPUT" | jq -r '
      (.tool_input // {}) as $ti
      | [$ti.file_path?, $ti.path?]
      | .[] | select(type == "string" and . != "")' 2>/dev/null
    printf '%s' "$INPUT" | jq -r '
      (.tool_input // {}) as $ti
      | [$ti.command?, $ti.patch?, $ti.input?]
      | map(select(type == "string" and . != ""))
      | join("\n")' 2>/dev/null \
      | sed -nE 's/^\*\*\* (Add|Update|Delete) File: (.+)$/\2/p; s/^\*\*\* Move to: (.+)$/\1/p'
  } | awk '{gsub(/^[ \t]+|[ \t\r]+$/, "")} NF && !seen[$0]++'
}

patch_text() {
  printf '%s' "$INPUT" | jq -r '
    (.tool_input // {}) as $ti
    | [$ti.command?, $ti.patch?, $ti.input?]
    | map(select(type == "string" and . != ""))
    | join("\n")' 2>/dev/null
}

# Section kinds that name this path in the patch text, one per line: Add,
# Update, Delete, or Move (the path is a "*** Move to:" target).
patch_kinds_for_path() {
  patch_text | awk -v target="$1" '
    function trim(s) { gsub(/^[ \t]+|[ \t\r]+$/, "", s); return s }
    /^\*\*\* (Add|Update|Delete) File: / {
      p = $0; sub(/^\*\*\* (Add|Update|Delete) File: /, "", p)
      if (trim(p) == target) print $2
      next
    }
    /^\*\*\* Move to: / {
      p = $0; sub(/^\*\*\* Move to: /, "", p)
      if (trim(p) == target) print "Move"
    }'
}

# Lines this patch adds to the path ("+" lines of its Add/Update sections,
# marker stripped). Context and removed lines are not new content.
patch_added_lines_for_path() {
  patch_text | awk -v target="$1" '
    function trim(s) { gsub(/^[ \t]+|[ \t\r]+$/, "", s); return s }
    /^\*\*\* (Add|Update|Delete) File: / {
      p = $0; sub(/^\*\*\* (Add|Update|Delete) File: /, "", p)
      insec = (trim(p) == target && $2 != "Delete")
      next
    }
    /^\*\*\* (Move to:|End Patch)/ { if ($0 ~ /^\*\*\* End Patch/) insec = 0; next }
    insec && /^\+/ { print substr($0, 2) }'
}

# True when a path names a dotenv file, matching the env guard's basename
# patterns case-insensitively (".ENV" is the same file on a case-insensitive
# filesystem) and checking the symlink-resolved target too.
is_env_like_path() {
  local path="$1" cand base
  for cand in "$path" "$(normalize_path "$path")"; do
    base="$(basename "$cand" 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    case "$base" in
      .env|.env.*|*.env|*.env.*) return 0 ;;
    esac
  done
  return 1
}

# Prints the refusal and returns 2. payload_for_path runs in a command
# substitution, so the PreToolUse caller turns that status into the exit.
deny_env_edit() {
  printf 'Edit to dotenv file %s denied by hq-codex-hook-adapter.sh: %s\n' "$1" "$2" >&2
  return 2
}

# Per-path payload for the edit-class hooks. Carries the new content so
# content guards (env-file-no-trailing-newline) can inspect it: apply_patch
# "+" lines become new_string; a native Edit/Write keeps its own content
# fields. In PreToolUse a dotenv path whose new content cannot be determined
# is denied (status 2) instead of reaching the guard with nothing to inspect.
# Pass "post" as $2 after the tool ran: the write already happened, so it
# falls back to a path-only payload and never denies.
payload_for_path() {
  local path="$1" when="${2:-pre}" kinds content="" has_content=0 payload env_like=0
  is_env_like_path "$path" && env_like=1
  kinds="$(patch_kinds_for_path "$path")"
  if [ -n "$kinds" ]; then
    if [ "$when" = "pre" ] && [ "$env_like" = "1" ] && printf '%s\n' "$kinds" | grep -qx 'Move'; then
      deny_env_edit "$path" "a rename into a dotenv file hides its full content; write it with an Add File section instead"
      return 2
    fi
    if printf '%s\n' "$kinds" | grep -Eqx 'Add|Update'; then
      content="$(patch_added_lines_for_path "$path")"
      has_content=1
    elif ! printf '%s\n' "$kinds" | grep -qx 'Move'; then
      # Delete only: nothing new is written.
      has_content=1
    fi
  fi
  if [ "$has_content" = "0" ] && printf '%s' "$INPUT" | jq -e '
      (.tool_input // {}) as $ti
      | ($ti.content? | type) == "string"
        or ($ti.new_string? | type) == "string"
        or ($ti.edits? | type) == "array"' >/dev/null 2>&1; then
    if content="$(printf '%s' "$INPUT" | jq -er '
        (.tool_input // {}) as $ti
        | if ($ti.content? | type) == "string" then $ti.content
          elif ($ti.new_string? | type) == "string" then $ti.new_string
          else [$ti.edits[]? | .new_string? | select(type == "string")] | join("\n")
          end' 2>/dev/null)"; then
      has_content=1
    else
      content=""
    fi
  fi
  if [ "$when" = "pre" ] && [ "$has_content" = "0" ] && [ "$env_like" = "1" ]; then
    deny_env_edit "$path" "could not determine the new content to check"
    return 2
  fi
  # A symlink whose own name is not dotenv-like but whose target is: hand the
  # guard the resolved target so the registry "env" prefilter still matches.
  local guard_path="$path"
  if [ "$env_like" = "1" ]; then
    case "$(basename "$path" | tr '[:upper:]' '[:lower:]')" in
      .env|.env.*|*.env|*.env.*) ;;
      *) guard_path="$(normalize_path "$path")" ;;
    esac
  fi
  payload="$(printf '%s' "$INPUT" | jq --arg path "$guard_path" --arg content "$content" --argjson has "$has_content" '
    .tool_name = "Edit"
    | .tool_input = ({file_path: $path} + (if $has == 1 then {new_string: $content} else {} end))
  ' 2>/dev/null)"
  if [ -z "$payload" ]; then
    if [ "$when" = "pre" ] && [ "$env_like" = "1" ]; then
      deny_env_edit "$path" "could not build the guard payload"
      return 2
    fi
    payload="$(printf '%s' "$INPUT" | jq --arg path "$path" '.tool_name = "Edit" | .tool_input = {file_path: $path}')"
  fi
  printf '%s\n' "$payload"
}

normalize_path() {
  local path="$1"
  case "$path" in
    /*) ;;
    *) path="$HQ_ROOT/$path" ;;
  esac
  # realpath ships with coreutils (Linux, Git Bash) and modern macOS; fall
  # back to the lexical normalizer, then the raw path (python-free).
  realpath "$path" 2>/dev/null || hq_normpath "$path" 2>/dev/null || printf '%s' "$path"
}

block_core_edit_if_needed() {
  local path="$1"

  case "${HQ_BYPASS_CORE_PROTECT:-}" in
    1|true|TRUE|yes|YES) return 0 ;;
  esac

  local core_dir core_real target
  core_dir="$HQ_ROOT/core"
  core_real="$(normalize_path "$core_dir")"
  target="$(normalize_path "$path")"

  case "$target" in
    "$core_dir"/*|"$core_real"/*)
      printf 'Edits to core/ are denied by hq-codex-hook-adapter.sh (%s).\n' "$path" >&2
      exit 2
      ;;
  esac
}

block_template_edit_if_needed() {
  local path="$1"
  local template_dir template_real target
  template_dir="$HQ_ROOT/companies/_template"
  template_real="$(normalize_path "$template_dir")"
  target="$(normalize_path "$path")"
  case "$target" in
    "$template_dir"/*|"$template_real"/*)
      printf 'Edits to companies/_template/ are denied by hq-codex-hook-adapter.sh (%s).\n' "$path" >&2
      exit 2
      ;;
  esac
}

# Token-boundary regex deny for sensitive home-dir paths (mirrors the
# `.claude/settings.local.json` Read deny). Matches both absolute $HOME/
# and ~/ forms. START and END charsets are symmetric so write-redirect
# bypasses like `echo x >~/.env`, `cat<~/.env`, `|~/.env`, `;~/.env`
# are all caught. The `.env` token uses an END boundary so `.env.schema`,
# `.env.local`, `.envrc` correctly do NOT match - matching Claude's
# literal `Read(~/.env)` deny rather than a `~/.env*` glob.
block_sensitive_read_if_needed() {
  local text="$1"
  [ -z "$text" ] && return 0

  local home_real="${HOME%/}"
  local BND='($|[[:space:]"'"'"'=:;|<>])'
  local STA='(^|[[:space:]"'"'"'=:;|<>])'
  local alt="\\.ssh(/|${BND})|\\.aws/credentials${BND}|\\.aws/config${BND}|\\.gnupg(/|${BND})|\\.env${BND}|\\.netrc${BND}|\\.zshrc${BND}|\\.zprofile${BND}|\\.zshenv${BND}|\\.bashrc${BND}|\\.bash_profile${BND}"
  local abs_re="${STA}${home_real}/(${alt})"
  local tilde_re="${STA}~/(${alt})"

  if printf '%s' "$text" | grep -Eq "${abs_re}|${tilde_re}"; then
    printf 'Sensitive home-dir path access denied by hq-codex-hook-adapter.sh.\n' >&2
    exit 2
  fi
}

emit_context() {
  [ -z "$STDOUT_ACCUM" ] && return 0

  # A PreToolUse hook may return a structured denial with status 0. Preserve
  # that as Codex control flow; treating it as display context would allow the
  # operation the hook explicitly refused.
  if [ "$HOOK_EVENT" = "PreToolUse" ] && [ -n "$PRE_TOOL_BLOCK_REASON" ]; then
    jq -n --arg reason "$PRE_TOOL_BLOCK_REASON" '{
      decision: "block",
      reason: $reason,
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "deny",
        permissionDecisionReason: $reason
      }
    }'
    return 0
  fi

  # Stop decisions are control flow, not display context. Codex requires one
  # top-level JSON document; wrapping the gate's decision in `systemMessage`
  # would show the instruction but still let the turn end.
  if [ "$HOOK_EVENT" = "Stop" ] && [ -n "$STOP_BLOCK_REASON" ]; then
    jq -n --arg reason "$STOP_BLOCK_REASON" '{decision: "block", reason: $reason}'
    return 0
  fi

  local ctx
  ctx="$(context_text)"
  [ -z "$ctx" ] && return 0

  case "$HOOK_EVENT" in
    SessionStart|UserPromptSubmit|PostToolUse)
      jq -n --arg ctx "$ctx" --arg ev "$HOOK_EVENT" '{
        hookSpecificOutput: {
          hookEventName: $ev,
          additionalContext: $ctx
        }
      }'
      ;;
    Stop|PreCompact)
      jq -n --arg msg "$ctx" '{systemMessage: $msg}'
      ;;
  esac
}

codex_explicit_path_guard() {
  local cmd="$1" root_real cwd_real transcript candidate likely enabled reason
  root_real="$(cd -P -- "$HQ_ROOT" 2>/dev/null && pwd -P)" || return 0
  cwd_real="$(cd -P -- "$CWD" 2>/dev/null && pwd -P)" || return 0
  [ "$cwd_real" = "$root_real" ] || return 0

  likely="$(node "$HQ_ROOT/.codex/hooks/codex-explicit-path-guard.cjs" --candidate \
    "$HQ_ROOT" "$CWD" "$cmd" "" 2>/dev/null)" || return 0
  jq -e '.candidate == true' <<< "$likely" >/dev/null 2>&1 || return 0

  if [ -z "${HQ_CLI_BIN:-}" ]; then
    HQ_CLI_BIN="$(command -v hq 2>/dev/null || true)"
    export HQ_CLI_BIN
  fi
  enabled="$(node "$HQ_ROOT/.codex/hooks/codex-explicit-path-flag.cjs")" || enabled=false
  [ "$enabled" = "true" ] || return 0

  transcript="$(json_get '.transcript_path // empty')"
  candidate="$(node "$HQ_ROOT/.codex/hooks/codex-explicit-path-guard.cjs" \
    "$HQ_ROOT" "$CWD" "$cmd" "$transcript" 2>/dev/null)" || return 0
  jq -e '.deny == true' <<< "$candidate" >/dev/null 2>&1 || return 0

  reason="$(jq -r '.reason // empty' <<< "$candidate")"
  [ -n "$reason" ] || return 0
  jq -nc --arg ev "$HOOK_EVENT" --arg reason "$reason" '{
    hookSpecificOutput: {
      hookEventName: $ev,
      permissionDecision: "deny",
      permissionDecisionReason: $reason
    }
  }'
  exit 0
}

run_pre_tool_use() {
  local cmd read_path grep_path glob_path
  case "$TOOL_NAME" in
    spawn_agent)
      # Codex's native collaboration tool is Claude's canonical `Agent`
      # operation under a provider-specific name. Rewrite the payload as well
      # as the settings matcher key so instance-local Agent hooks enforce the
      # same decision on both runtimes.
      local agent_payload
      agent_payload="$(printf '%s' "$INPUT" | jq -c '.tool_name = "Agent"' 2>/dev/null)"
      [ -n "$agent_payload" ] || agent_payload="$INPUT"
      dispatch_settings_hooks "PreToolUse" "Agent" "$agent_payload"
      ;;
    Bash)
      cmd="$(json_get '.tool_input.command // empty')"
      [ -n "$cmd" ] && block_sensitive_read_if_needed "$cmd"
      [ -n "$cmd" ] && codex_explicit_path_guard "$cmd"
      dispatch_settings_hooks "PreToolUse" "Bash" "$INPUT"
      ;;
    Read)
      read_path="$(json_get '.tool_input.file_path // .tool_input.path // empty')"
      [ -n "$read_path" ] && block_sensitive_read_if_needed "$read_path"
      dispatch_settings_hooks "PreToolUse" "Read" "$INPUT"
      ;;
    view_image|ViewImage)
      # Codex image inline maps onto the Claude Read matcher so the
      # byte-cap guard runs without a second implementation.
      local image_payload image_path
      image_path="$(json_get '.tool_input.file_path // .tool_input.path // .tool_input.image_path // empty')"
      image_payload="$(printf '%s' "$INPUT" | jq -c --arg p "$image_path" '
        .tool_name = "Read"
        | if ($p != "" and ((.tool_input.file_path // "") == ""))
          then .tool_input.file_path = $p
          else .
          end
      ' 2>/dev/null)"
      [ -n "$image_payload" ] || image_payload="$INPUT"
      dispatch_settings_hooks "PreToolUse" "Read view_image" "$image_payload"
      ;;
    Grep)
      grep_path="$(json_get '.tool_input.path // empty')"
      [ -n "$grep_path" ] && block_sensitive_read_if_needed "$grep_path"
      dispatch_settings_hooks "PreToolUse" "Grep" "$INPUT"
      ;;
    Glob)
      glob_path="$(json_get '.tool_input.path // empty')"
      [ -n "$glob_path" ] && block_sensitive_read_if_needed "$glob_path"
      dispatch_settings_hooks "PreToolUse" "Glob" "$INPUT"
      ;;
    apply_patch|Edit|Write)
      local paths path payload canon
      # apply_patch payloads are edits. Query Edit first and then Write so
      # Edit-specific hooks keep their semantics while the Write set remains
      # covered; dispatch_settings_hooks de-duplicates shared records.
      case "$TOOL_NAME" in
        Edit) canon="Edit" ;;
        apply_patch) canon="Edit Write" ;;
        *) canon="Write" ;;
      esac
      paths="$(patch_paths)"
      [ -z "$paths" ] && return 0
      while IFS= read -r path; do
        [ -z "$path" ] && continue
        # Inline guards mirror Claude's native permission denies (not in the
        # settings.json hooks block), so they stay hard-coded here.
        block_core_edit_if_needed "$path"
        block_template_edit_if_needed "$path"
        block_sensitive_read_if_needed "$path"
        payload="$(payload_for_path "$path" pre)" || exit 2
        dispatch_settings_hooks "PreToolUse" "$canon" "$payload"
      done <<< "$paths"
      ;;
    *)
      # Provider, plugin, and MCP tools are an open set. Forward their native
      # name unchanged so custom settings/master hooks can match them without
      # requiring a release of this adapter for every new tool.
      [ -n "$TOOL_NAME" ] && dispatch_settings_hooks "PreToolUse" "$TOOL_NAME" "$INPUT"
      ;;
  esac
}

run_post_tool_use() {
  case "$TOOL_NAME" in
    spawn_agent)
      # spawn_agent returns launch metadata while the child is still running,
      # not the completed Agent result expected by journal-autocapture. Keep
      # the acknowledgement provider-native; SubagentStop carries lifecycle
      # completion, and native/custom post hooks can still match spawn_agent.
      dispatch_settings_hooks "PostToolUse" "spawn_agent" "$INPUT"
      ;;
    Bash)
      # Adapter-only supplement (not registered in settings.json for Claude):
      # capture resource-registry entries from bash commands. Kept so faithful
      # settings mirroring does not drop it; reconcile into settings.json if
      # Claude should run it too.
      run_hook "auto-capture-registry" "$HOOK_DIR/auto-capture-registry.sh" "$INPUT" "advisory"
      dispatch_settings_hooks "PostToolUse" "Bash" "$INPUT"
      ;;
    apply_patch|Edit|Write)
      local paths path payload canon
      case "$TOOL_NAME" in
        Edit) canon="Edit" ;;
        apply_patch) canon="Edit Write" ;;
        *) canon="Write" ;;
      esac
      paths="$(patch_paths)"
      [ -z "$paths" ] && return 0
      # Per-path so hq-autocommit/auto-mirror/journal see each file; skip the
      # company fan-out here and run it once for the whole edit event below.
      while IFS= read -r path; do
        [ -z "$path" ] && continue
        payload="$(payload_for_path "$path" post)"
        # apply_patch payloads are edits. Query the Edit matcher first so
        # Edit-specific hooks still run when a Write prefilter would skip
        # them, then query Write for the superset; dispatch_settings_hooks
        # de-duplicates shared hook records across both matcher sets.
        dispatch_settings_hooks "PostToolUse" "$canon" "$payload" skip_master
      done <<< "$paths"
      run_master_hook "PostToolUse" "$INPUT" "advisory"
      ;;
    update_plan|ExitPlanMode)
      # Codex's native plan tool (update_plan) maps to Claude's ExitPlanMode.
      dispatch_settings_hooks "PostToolUse" "ExitPlanMode" "$INPUT"
      ;;
    web_search|WebSearch)
      # If this Codex build reports web searches as a tool event, dispatch the
      # WebSearch-matched hooks (journal-autocapture). Rewrite the tool_name to
      # the canonical "WebSearch" the hook keys on (payload already carries the
      # query + tool_response); otherwise the record would be empty.
      local ws_payload
      ws_payload="$(printf '%s' "$INPUT" | jq -c '.tool_name = "WebSearch"' 2>/dev/null)"
      [ -n "$ws_payload" ] || ws_payload="$INPUT"
      dispatch_settings_hooks "PostToolUse" "WebSearch" "$ws_payload"
      ;;
    *)
      [ -n "$TOOL_NAME" ] && dispatch_settings_hooks "PostToolUse" "$TOOL_NAME" "$INPUT"
      ;;
  esac
}

# US-010: explicitly dispatch Work Mesh Live enqueue hooks with harness=codex.
# settings/master also pick them up; this keeps dispatch correct if settings lag.
# Unit tests set HQ_WORK_MESH_FORCE_ADAPTER_DISPATCH=1 to exercise this path
# without mirroring the full settings.json fan-out.
work_mesh_live_dispatch() {
  local event="$1" script="$2" payload="${3:-$INPUT}"
  local path="$HQ_ROOT/core/hooks/$event/$script"
  [ -f "$path" ] || return 0
  HQ_WORK_MESH_HARNESS=codex HQ_HARNESS=codex \
    run_hook "work-mesh-live" "$path" "$payload" "advisory"
}

if [ "${HQ_WORK_MESH_FORCE_ADAPTER_DISPATCH:-}" = "1" ]; then
  case "$HOOK_EVENT" in
    SessionStart) work_mesh_live_dispatch SessionStart 35-work-mesh-session-start.sh ;;
    UserPromptSubmit) work_mesh_live_dispatch UserPromptSubmit 35-work-mesh-turn-start.sh ;;
    Stop) work_mesh_live_dispatch Stop 70-work-mesh-turn-end.sh ;;
    SessionEnd) work_mesh_live_dispatch SessionEnd 35-work-mesh-session-end.sh ;;
    PostToolUse) work_mesh_live_dispatch PostToolUse 35-work-mesh-tool-writes.sh ;;
  esac
  # Unit-test / settings-lag path: do not also mirror the full settings fan-out.
  emit_diag
  emit_context
  exit 0
fi

case "$HOOK_EVENT" in
  SessionStart)
    # Detached Codex lanes mint a new engine session id. Bind the parent's
    # company onto that id before PreToolUse, or company-path reads fail closed.
    if [ -n "$HQ_ROOT" ] && [ -n "$SESSION_ID" ]; then
      # shellcheck source=../../core/scripts/lib/session-scope-capability.sh
      . "$HQ_ROOT/core/scripts/lib/session-scope-capability.sh" 2>/dev/null || true
      # shellcheck source=../../core/scripts/lib/session-auto-bind.sh
      . "$HQ_ROOT/core/scripts/lib/session-auto-bind.sh" 2>/dev/null || true
      if command -v session_auto_bind_apply >/dev/null 2>&1; then
        session_auto_bind_apply "$HQ_ROOT" "$SESSION_ID" "${HQ_PARENT_SESSION_ID:-}" || true
      fi
    fi
    # Codex-only supplement: nudge Codex to honor HQ checkpoint cadence. No
    # Claude analog, so it is not in settings.json. Runs before the mirrored
    # SessionStart hooks (migrate -> inject -> ... in settings.json order).
    run_hook "inject-codex-checkpoint-reprompt" "$HOOK_DIR/inject-codex-checkpoint-reprompt.sh" "$INPUT" "advisory"
    # Production: settings → master → core/hooks with HQ_HARNESS=codex exported.
    dispatch_settings_hooks "SessionStart" "ANY" "$INPUT"
    ;;
  UserPromptSubmit)
    # Clarification uses request_user_input (instructed by turn-start additionalContext).
    dispatch_settings_hooks "UserPromptSubmit" "ANY" "$INPUT"
    ;;
  PreToolUse)
    run_pre_tool_use
    ;;
  PostToolUse)
    run_post_tool_use
    ;;
  Stop)
    # checkpoint-stop-gate emits decision:block; emit_context translates that to
    # Codex's Stop block protocol. The gate is fail-open, so launch failures
    # stay advisory.
    dispatch_settings_hooks "Stop" "ANY" "$INPUT"
    ;;
  PreCompact)
    dispatch_settings_hooks "PreCompact" "ANY" "$INPUT"
    ;;
  # Codex supports these lifecycle events natively; settings.json registers the
  # master-hook company/personal/pack fan-out on each (SessionEnd has live
  # listeners). Side-effect only — emit_context has no shape for them, so their
  # output is dropped and the exit code is ignored by Codex.
  SessionEnd)
    dispatch_settings_hooks "SessionEnd" "ANY" "$INPUT"
    ;;
  SubagentStop)
    # Codex reports completion here, separately from spawn_agent's asynchronous
    # launch acknowledgement. Feed the completed lifecycle payload through the
    # Agent-matched PostToolUse hooks (not its master entry, which belongs to
    # the native SubagentStop event below) so journal-autocapture records a real
    # result exactly once.
    agent_payload="$(printf '%s' "$INPUT" | jq -c '
      .tool_name = "Agent"
      | .tool_input = ((.tool_input // {}) + {
          description: (
            .tool_input.description
            // .task_name
            // .agent_type
            // .agent_id
            // "agent"
          )
        })
      | .tool_response = (
          .tool_response
          // .result
          // .last_assistant_message
          // .output
          // {
            status: (.status // "completed"),
            agent_id: (.agent_id // "")
          }
        )
    ' 2>/dev/null || true)"
    [ -n "$agent_payload" ] && dispatch_settings_hooks "PostToolUse" "Agent" "$agent_payload" skip_master
    dispatch_settings_hooks "SubagentStop" "ANY" "$INPUT"
    ;;
esac

emit_diag
emit_context
exit 0
