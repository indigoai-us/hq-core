#!/usr/bin/env bash
# hq-core: public
# hq-agent-session.sh — on-box HQ Agent Session entrypoint (contract owner).
#
# Reads one JSON request from stdin (agent-session-request.schema.json),
# validates, admits contract version, resolves root/company fail-closed,
# assembles system.txt / user.txt, bootstraps session hooks, dispatches the
# provider adapter, and emits one JSON response on stdout
# (agent-session-response.schema.json) on EVERY exit path.
#
# Exit codes:
#   0  success
#   2  invalid request (schema)
#   3  HQ root rejected (symlink / invalid)
#   4  unsupported provider
#   5  contract version too new (CONTRACT_VERSION_TOO_NEW)
#   6  company authorization failure
#   1  other runtime failure
#
# Usage:
#   core/scripts/hq-agent-session.sh < request.json > response.json

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="$SCRIPT_DIR/lib"

# --- provider CLI PATH -------------------------------------------------------
# Provider CLIs install per-user, not system-wide: grok -> ~/.grok/bin,
# and the hq/claude shims -> ~/.local/bin. A LOGIN shell picks those up from
# the user's profile, but hq-agent-session is dispatched from a NON-login
# context (systemd unit -> sudo -u <agent> bash -c ...), whose PATH is the
# system default only. Every adapter invokes its binary by BARE NAME, so on a
# grok box the turn died at `grok: command not found` (exit 127) while codex
# boxes survived purely because codex happens to be installed under
# /usr/local/bin — i.e. the direct path worked by luck, not by design.
# Prepend the per-user bin dirs once, here, so EVERY adapter resolves its
# binary the same way regardless of how the session was invoked.
# Idempotent: skips dirs already on PATH, and never adds a dir that is absent.
for _hq_bin_dir in "${HOME:-}/.grok/bin" "${HOME:-}/.local/bin" "${HOME:-}/bin"; do
  if [ -n "${HOME:-}" ] && [ -d "$_hq_bin_dir" ]; then
    case ":${PATH}:" in
      *":${_hq_bin_dir}:"*) ;;
      *) PATH="${_hq_bin_dir}:${PATH}" ;;
    esac
  fi
done
unset _hq_bin_dir
export PATH

# shellcheck source=lib/session-authz.sh
. "$LIB_DIR/session-authz.sh"
# shellcheck source=lib/session-version.sh
. "$LIB_DIR/session-version.sh"
# shellcheck source=lib/session-system-prompt.sh
. "$LIB_DIR/session-system-prompt.sh"
# shellcheck source=lib/session-brief-constants.sh
. "$LIB_DIR/session-brief-constants.sh"
# shellcheck source=lib/session-policy-inject.sh
. "$LIB_DIR/session-policy-inject.sh"
# shellcheck source=lib/session-skill-catalog.sh
. "$LIB_DIR/session-skill-catalog.sh"
# shellcheck source=lib/session-skill-dispatch.sh
. "$LIB_DIR/session-skill-dispatch.sh"
# shellcheck source=lib/session-hooks.sh
. "$LIB_DIR/session-hooks.sh"
# shellcheck source=lib/session-resume.sh
. "$LIB_DIR/session-resume.sh"
# shellcheck source=lib/session-durable-writes.sh
. "$LIB_DIR/session-durable-writes.sh"
# shellcheck source=lib/session-timing.sh
. "$LIB_DIR/session-timing.sh"
# shellcheck source=lib/provider-adapter.sh
. "$LIB_DIR/provider-adapter.sh"
# shellcheck source=lib/session-reply-contract.sh
. "$LIB_DIR/session-reply-contract.sh"

# --- response emission (every path) ------------------------------------------

SESSION_EXIT_CODE=1
SESSION_DISPOSITION="error"
SESSION_TEXT=""
SESSION_OUTCOME=""
SESSION_OUTCOME_REASON=""
SESSION_ARTIFACTS_JSON='[]'
SESSION_RUN_DIR=""
SESSION_SYSTEM_PROMPT_BYTES=""
SESSION_SYSTEM_PROMPT_MODE=""
SESSION_CONTRACT_VERSION=1
SESSION_CONTRACT_DOWNGRADE=0
SESSION_BLOCKED_BY=""
SESSION_PROVIDER_TEXT=""
SESSION_HQ_ROOT=""
SESSION_COMPANY_DIR=""
SESSION_REQ_JSON=""
SESSION_RUN_ID=""
# US-406 policy / skill envelope diagnostics
SESSION_POLICY_OVERRIDES_JSON='[]'
SESSION_POLICIES_TRUNCATED=0
SESSION_POLICIES_INJECTED=0
SESSION_SKILLS_AVAILABLE=0
SESSION_SKILL_BODY_TRUNCATED=0
SESSION_SKILL_CLARIFY=0
SESSION_SKILL_SUGGESTIONS=""
SESSION_SKILL_DISPATCHED=0
# US-408 resume + durable writes
SESSION_RESUME_FALLBACK=0
SESSION_RESUME_SUPPORTED=""
SESSION_NON_DURABLE_JSON='[]'
SESSION_PROJECT_DIR=""
SESSION_RUN_START_EPOCH=""
# US-411 assembly timing
SESSION_ASSEMBLY_MS_JSON="{}"
SESSION_ASSEMBLY_BUDGET_EXCEEDED=0

# --- provider liveness heartbeat ---------------------------------------------
# The dispatch supervisor (hq-agent-dispatch) counts a run as making progress
# when its stdout grows, its stderr grows, or the agent-status text CHANGES.
# On the hq-session contract path none of the first two can happen while the
# provider works: the engine's stdout is redirected into the response envelope
# by the caller, and this script captures the provider's own stdout AND stderr
# to files (see session_provider_dispatch below). That left the status text as
# the only signal, and nothing wrote it — so a quiet turn read as idle and was
# SIGKILLed at the idle timeout. Confirmed live on a fleet box 2026-07-25: a
# silent engine under the real supervisor returned rc=124
# timeoutReason=idle_no_progress. Long turns had been surviving only when
# unrelated activity happened to write something in time, which makes the
# failure intermittent rather than absent.
#
# hq-pro #1567 made HQ_AGENT_STATUS_FILE actually reach this process and stopped
# the supervisor unlinking it, so writing here is now the designed signal. The
# provider gets a separate status file and this relay is the sole writer to the
# supervisor file; otherwise agent-status and the heartbeat can overwrite each
# other between the heartbeat's read and write.
SESSION_HEARTBEAT_PID=""
SESSION_HEARTBEAT_OUTPUT_FILE="${HQ_AGENT_STATUS_FILE:-}"
SESSION_AGENT_STATUS_FILE=""

session_heartbeat_configure() {
  local run_dir="${1:-}"
  [ -n "$SESSION_HEARTBEAT_OUTPUT_FILE" ] || return 0
  [ -n "$run_dir" ] || return 0

  SESSION_AGENT_STATUS_FILE="$run_dir/agent-status.txt"
  if ! : > "$SESSION_AGENT_STATUS_FILE"; then
    SESSION_AGENT_STATUS_FILE=""
    return 0
  fi
  chmod 600 "$SESSION_AGENT_STATUS_FILE" 2>/dev/null || true
  export HQ_AGENT_STATUS_FILE="$SESSION_AGENT_STATUS_FILE"
}

session_heartbeat_start() {
  [ -n "$SESSION_HEARTBEAT_OUTPUT_FILE" ] || return 0
  [ -n "$SESSION_AGENT_STATUS_FILE" ] || return 0
  [ -z "$SESSION_HEARTBEAT_PID" ] || return 0
  local interval="${HQ_AGENT_STATUS_HEARTBEAT_SECONDS:-30}"
  case "$interval" in ''|*[!0-9]*) interval=30 ;; esac
  [ "$interval" -ge 1 ] || interval=30
  (
    _hb_seen=""
    _hb_base=""
    _hb_elapsed=0
    _hb_next="$interval"
    while :; do
      # Poll agent-status often enough to preserve the existing near-immediate
      # thinking-line updates, but write heartbeat-only changes at the configured
      # interval so the supervisor still observes useful progress.
      sleep 1 || exit 0
      _hb_elapsed=$((_hb_elapsed + 1))
      _hb_cur="$(head -c 80 "$SESSION_AGENT_STATUS_FILE" 2>/dev/null || true)"
      _hb_write=0
      if [ "$_hb_cur" != "$_hb_seen" ]; then
        _hb_seen="$_hb_cur"
        _hb_base="$(printf '%s' "$_hb_cur" | cut -c1-56)"
        _hb_elapsed=0
        _hb_next="$interval"
        _hb_write=1
      elif [ "$_hb_elapsed" -ge "$_hb_next" ]; then
        _hb_next=$((_hb_next + interval))
        _hb_write=1
      fi
      [ "$_hb_write" -eq 1 ] || continue

      if [ -n "$_hb_base" ]; then
        if [ "$_hb_elapsed" -gt 0 ]; then
          _hb_mine="$_hb_base (${_hb_elapsed}s)"
        else
          _hb_mine="$_hb_base"
        fi
      elif [ "$_hb_elapsed" -gt 0 ]; then
        _hb_mine="working (${_hb_elapsed}s)"
      else
        _hb_mine="working"
      fi
      # A status write must never be able to fail the turn.
      printf '%s' "$_hb_mine" > "$SESSION_HEARTBEAT_OUTPUT_FILE" 2>/dev/null || exit 0
    done
  ) &
  SESSION_HEARTBEAT_PID=$!
}

session_heartbeat_stop() {
  [ -n "${SESSION_HEARTBEAT_PID:-}" ] || return 0
  kill "$SESSION_HEARTBEAT_PID" 2>/dev/null || true
  wait "$SESSION_HEARTBEAT_PID" 2>/dev/null || true
  SESSION_HEARTBEAT_PID=""
}

# emit_response then exit with SESSION_EXIT_CODE
emit_and_exit() {
  # Every exit path funnels through here, so this is the one place that
  # guarantees the background loop cannot outlive the turn.
  session_heartbeat_stop
  local resp opt_json
  if [ -z "${SESSION_DECISION:-}" ] && [ -n "${SESSION_HQ_ROOT:-}" ] && [ -n "${SESSION_LANE_ID:-}" ]; then
    SESSION_DECISION="$(session_read_lane_decision "$SESSION_HQ_ROOT" "$SESSION_LANE_ID" 2>/dev/null || true)"
  fi
  local bytes_json="null"
  local cv_json="1"
  local downgrade_json="false"
  local trunc_json="0"
  local skills_json="0"
  local skill_trunc_json="false"
  local overrides_json='[]'
  local resume_fallback_json="false"
  local resume_supported_json="null"
  local non_durable_json='[]'
  local assembly_ms_json='{}'
  local assembly_budget_json="false"

  case "${SESSION_SYSTEM_PROMPT_BYTES:-}" in
    ''|*[!0-9]*) bytes_json="null" ;;
    *) bytes_json="${SESSION_SYSTEM_PROMPT_BYTES}" ;;
  esac
  case "${SESSION_CONTRACT_VERSION:-}" in
    ''|*[!0-9]*) cv_json="1" ;;
    *) cv_json="${SESSION_CONTRACT_VERSION}" ;;
  esac
  if [ "${SESSION_CONTRACT_DOWNGRADE:-0}" = "1" ]; then
    downgrade_json="true"
  fi
  case "${SESSION_POLICIES_TRUNCATED:-0}" in
    ''|*[!0-9]*) trunc_json="0" ;;
    *) trunc_json="${SESSION_POLICIES_TRUNCATED}" ;;
  esac
  case "${SESSION_SKILLS_AVAILABLE:-0}" in
    ''|*[!0-9]*) skills_json="0" ;;
    *) skills_json="${SESSION_SKILLS_AVAILABLE}" ;;
  esac
  if [ "${SESSION_SKILL_BODY_TRUNCATED:-0}" = "1" ]; then
    skill_trunc_json="true"
  fi
  overrides_json="${SESSION_POLICY_OVERRIDES_JSON:-[]}"
  if ! printf '%s' "$overrides_json" | jq -e . >/dev/null 2>&1; then
    overrides_json='[]'
  fi
  if [ "${SESSION_RESUME_FALLBACK:-0}" = "1" ]; then
    resume_fallback_json="true"
  fi
  case "${SESSION_RESUME_SUPPORTED:-}" in
    true|false) resume_supported_json="${SESSION_RESUME_SUPPORTED}" ;;
    *) resume_supported_json="null" ;;
  esac
  non_durable_json="${SESSION_NON_DURABLE_JSON:-[]}"
  if ! printf '%s' "$non_durable_json" | jq -e . >/dev/null 2>&1; then
    non_durable_json='[]'
  fi
  # NOTE: never use ${SESSION_ASSEMBLY_MS_JSON:-{}} — bash parses the closing
  # } of {} as end of parameter expansion and appends a stray brace.
  assembly_ms_json="${SESSION_ASSEMBLY_MS_JSON:-}"
  if [ -z "$assembly_ms_json" ]; then
    assembly_ms_json='{}'
  fi
  if ! printf '%s' "$assembly_ms_json" | jq -e . >/dev/null 2>&1; then
    assembly_ms_json='{}'
  fi
  if [ "${SESSION_ASSEMBLY_BUDGET_EXCEEDED:-0}" = "1" ]; then
    assembly_budget_json="true"
  fi

  # Build optional fields (null bytes → omit systemPromptBytes)
  opt_json="$(jq -nc \
    --arg runDir "${SESSION_RUN_DIR:-}" \
    --argjson bytes "$bytes_json" \
    --arg mode "${SESSION_SYSTEM_PROMPT_MODE:-}" \
    --argjson downgrade "$downgrade_json" \
    --arg blockedBy "${SESSION_BLOCKED_BY:-}" \
    --argjson policiesTruncated "$trunc_json" \
    --argjson policyOverrides "$overrides_json" \
    --argjson skillsAvailable "$skills_json" \
    --argjson skillBodyTruncated "$skill_trunc_json" \
    --argjson resumeFallback "$resume_fallback_json" \
    --argjson resumeSupported "$resume_supported_json" \
    --argjson nonDurableWrites "$non_durable_json" \
    --arg projectDir "${SESSION_PROJECT_DIR:-}" \
    --argjson assemblyMs "$assembly_ms_json" \
    --argjson assemblyBudgetExceeded "$assembly_budget_json" \
    '
      {}
      | if $runDir != "" then .runDir = $runDir else . end
      | if $bytes != null then .systemPromptBytes = $bytes else . end
      | if $mode != "" then .systemPromptMode = $mode else . end
      | if $downgrade == true then .contractVersionDowngrade = true else . end
      | if $blockedBy != "" then .blockedBy = $blockedBy else . end
      | .policiesTruncated = $policiesTruncated
      | if ($policyOverrides | length) > 0 then .policyOverrides = $policyOverrides else . end
      | .skillsAvailable = $skillsAvailable
      | if $skillBodyTruncated == true then .skillBodyTruncated = true else . end
      | if $resumeFallback == true then .resumeFallback = true else . end
      | if $resumeSupported != null then .resumeSupported = $resumeSupported else . end
      | if ($nonDurableWrites | length) > 0 then .nonDurableWrites = $nonDurableWrites else . end
      | if $projectDir != "" then .projectDir = $projectDir else . end
      | if ($assemblyMs | type) == "object" and ($assemblyMs | length) > 0 then .assemblyMs = $assemblyMs else . end
      | if $assemblyBudgetExceeded == true then .assemblyBudgetExceeded = true else . end
    ')" || opt_json="{}"

  # NOTE: do not use ${opt_json:-{}} — bash parses the closing } of {} as end of
  # parameter expansion and appends a stray brace to a non-empty value.
  if [ -z "${opt_json:-}" ]; then
    opt_json='{}'
  fi
  if [ -z "${SESSION_ARTIFACTS_JSON:-}" ]; then
    SESSION_ARTIFACTS_JSON='[]'
  fi
  resp="$(jq -nc \
    --argjson cv "$cv_json" \
    --arg disposition "${SESSION_DISPOSITION:-error}" \
    --arg decision "${SESSION_DECISION:-}" \
    --arg text "${SESSION_TEXT:-}" \
    --argjson artifacts "$SESSION_ARTIFACTS_JSON" \
    --argjson extra "$opt_json" \
    '{
      contractVersion: $cv,
      disposition: $disposition,
      text: $text,
      artifacts: $artifacts
    } + (if ($decision | IN("done", "blocked", "ask")) then {decision:$decision} else {} end) + $extra')" \
    || resp='{"contractVersion":1,"disposition":"error","text":"hq-agent-session: envelope encode failed","artifacts":[]}'

  resp="$(session_reply_contract_add_outcome_fields "$resp")" \
    || resp='{"contractVersion":1,"disposition":"error","text":"hq-agent-session: outcome encode failed","artifacts":[]}'

  printf '%s\n' "$resp"
  exit "${SESSION_EXIT_CODE:-1}"
}

session_failure_strip_controls() {
  local esc bel
  esc="$(printf '\033')"
  bel="$(printf '\007')"
  LC_ALL=C sed \
    -e "s#${esc}\\[[0-9;?]*[ -/]*[@-~]##g" \
    -e "s#${esc}\\][^${bel}${esc}]*${bel}##g" \
    -e "s#${esc}\\][^${bel}${esc}]*${esc}\\\\##g" \
    | LC_ALL=C tr -d '\000-\011\013-\037\177'
}

session_failure_utf8_cut() {
  local bytes="${1:-300}"
  head -c "$bytes" | iconv -c -f UTF-8 -t UTF-8 2>/dev/null || true
}

# A CLI error line can carry a link ("raise it at https://...") or a token-like
# string. Neither belongs in a run reason: each URL becomes [link], and a run of
# 32 or more token characters that is not part of a path (no "/" next to it)
# becomes [REDACTED]. Path text is kept as written.
session_failure_scrub_links() {
  local tok='[A-Za-z0-9+_=.-]{32,}' edge='[^A-Za-z0-9+/_=.-]'
  LC_ALL=C sed -E \
    -e 's#[A-Za-z][A-Za-z0-9+.-]*://[^][:space:]|()<>"]*#[link]#g' \
    -e "s#(^|${edge})${tok}(${edge}|\$)#\\1[REDACTED]\\2#g" \
    -e "s#(^|${edge})${tok}(${edge}|\$)#\\1[REDACTED]\\2#g" \
    -e 's#[[:space:]]{2,}# #g' \
    -e 's#[[:space:]]+$##'
}

# The opening words of a provider's usage, session or spend limit refusal. This
# is a loose first filter that decides which line to keep; company-jobs matches
# the exact sentences before it treats a run as usage-limited.
session_provider_limit_sentence() {
  case "${1:-}" in
    "You've hit your"*" limit"*|"You’ve hit your"*" limit"*|"You've reached your"*" limit"*|"You’ve reached your"*" limit"*) return 0 ;;
    "You're out of"*" usage"*|"You’re out of"*" usage"*) return 0 ;;
    "Claude AI usage limit reached"*|"Claude usage limit reached"*|"Usage limit reached"*|"usage limit reached"*) return 0 ;;
    "Session limit reached"*|"Weekly limit reached"*|"5-hour limit reached"*|"Spending cap reached"*) return 0 ;;
  esac
  return 1
}

session_claude_cli_error_line() {
  case "${1:-}" in
    "API Error"*|"Error: "*|"Failed to authenticate"*|"Invalid API key"*|"Invalid auth token"*|"Not logged in"*|"OAuth token"*|"Credit balance is too low"*|"Prompt is too long"*|"Request rejected"*) return 0 ;;
  esac
  session_provider_limit_sentence "${1:-}"
}

# The provider limit line that ends stderr, or nothing. Codex writes its banner
# and the prompt echo to stderr before the refusal, so the refusal is read from
# the end of the file. It counts only when it is the last non-empty line, or
# when every non-empty line after it is a known Codex trailer ("tokens used"
# and its count). A tool's limit line followed by a later error does not count.
session_provider_limit_from_stderr() {
  local file="${1:-}" line bare
  [ -s "$file" ] || return 1
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in
      "tokens used"*) continue ;;
      *[!0-9,]*) ;;
      *) continue ;;
    esac
    bare="${line#ERROR: }"
    bare="${bare#Error: }"
    # Codex reports a limit hit while compacting behind this prefix.
    bare="${bare#Error running remote compact task: }"
    if session_provider_limit_sentence "$bare"; then
      printf '%s' "$line"
      return 0
    fi
    return 1
  done <<EOF
$(tail -c 4096 "$file" | session_failure_strip_controls | awk 'NF { l[++n] = $0 } END { for (i = n; i > n - 5 && i > 0; i--) print l[i] }')
EOF
  return 1
}

session_provider_failure_text() {
  local rd="${1:-}" rc="${2:-1}" provider="${3:-}" detail="" line="" size lines
  if [ -s "$rd/provider.stderr" ]; then
    # A limit line that ends stderr goes first, cleaned, on its own line. The
    # start of stderr follows on the last line without that raw line, so a run
    # that is not usage-limited can rebuild its original reason from the two.
    if line="$(session_provider_limit_from_stderr "$rd/provider.stderr")"; then
      detail="$(head -c 4096 "$rd/provider.stderr" | session_failure_strip_controls \
        | HQ_SESSION_LIMIT_LINE="$line" awk '{ t = $0; sub(/^[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t); if (t != ENVIRON["HQ_SESSION_LIMIT_LINE"]) print }' \
        | tr '\n' ' ' | session_failure_utf8_cut 500)"
      detail="${detail%"${detail##*[![:space:]]}"}"
      line="$(printf '%s' "$line" | session_failure_scrub_links | session_failure_utf8_cut 300)"
      if [ -n "$detail" ]; then
        detail="$line"$'\n'"$detail"
      else
        detail="$line"
      fi
    else
      detail="$(head -c 4096 "$rd/provider.stderr" | session_failure_strip_controls | tr '\n' ' ' | session_failure_utf8_cut 500)"
    fi
  elif [ "$provider" = "claude" ] && [ -s "$rd/provider.stdout" ]; then
    size="$(wc -c < "$rd/provider.stdout" | tr -d '[:space:]')"
    lines=99
    if [ "${size:-1025}" -le 1024 ]; then
      lines="$(session_failure_strip_controls < "$rd/provider.stdout" | awk 'NF { n++ } END { print n + 0 }')"
      line="$(session_failure_strip_controls < "$rd/provider.stdout" | awk 'NF { last = $0 } END { print last }')"
      line="${line#"${line%%[![:space:]]*}"}"
    fi
    if [ "${lines:-99}" -le 2 ] && session_claude_cli_error_line "$line"; then
      detail="$(printf '%s' "$line" | session_failure_scrub_links | session_failure_utf8_cut 300)"
    fi
  fi
  detail="${detail#"${detail%%[![:space:]]*}"}"
  detail="${detail%"${detail##*[![:space:]]}"}"
  if [ -n "$detail" ]; then
    printf 'hq-agent-session: provider failed (exit %s): %s' "$rc" "$detail"
  else
    printf 'hq-agent-session: provider failed (exit %s)' "$rc"
  fi
}

# Provider stdout with last-message fallback (codex-cli 0.145.0, AE incident
# 2026-07-28): newer codex builds can stream the final answer to stderr and
# leave stdout empty, which read as "no reply" and became a task-failed post
# over a completed run. Adapters that support it write the last agent message
# to $run_dir/last-message.txt; an empty stdout falls back to that file.
session_read_provider_out() {
  local rd="${1:-}" provider="${2:-}" out
  out="$(cat "$rd/provider.stdout" 2>/dev/null || true)"
  if [ -z "$out" ] && [ -s "$rd/last-message.txt" ]; then
    out="$(cat "$rd/last-message.txt" 2>/dev/null || true)"
  fi
  # Last resort, codex only (AE 2026-07-28, second shape): a long agent run
  # that ends on hook/auto-checkpoint activity finishes with NO final agent
  # message, so stdout AND --output-last-message are both empty even though
  # the real answer was emitted mid-run to stderr as a "codex" block. Extract
  # the LAST such block; stop at the next hook/diff/usage marker. Codex-only:
  # other providers do not use this stderr framing.
  if [ -z "$out" ] && [ "$provider" = "codex" ] && [ -s "$rd/provider.stderr" ]; then
    out="$(awk '
      /^codex$/ { blk=""; cap=1; next }
      cap && (/^hook: / || /^diff --git / || /^tokens used/ || /^OpenAI Codex/) { cap=0 }
      cap { blk = blk $0 "\n" }
      END { printf "%s", blk }
    ' "$rd/provider.stderr" 2>/dev/null || true)"
    # Trim trailing blank lines.
    out="$(printf '%s' "$out" | sed -e :a -e '/^[[:space:]]*$/{$d;N;ba' -e '}')"
  fi
  printf '%s' "$out"
}

# trap: always emit a valid envelope even on unexpected failure
_cleanup_trap() {
  local ec=$?
  # If we already emitted via emit_and_exit, don't double-print.
  [ "${SESSION_EMITTED:-0}" = "1" ] && exit "$ec"
  if [ -z "${SESSION_TEXT:-}" ]; then
    SESSION_TEXT="hq-agent-session: unexpected failure (exit $ec)"
  fi
  SESSION_DISPOSITION="${SESSION_DISPOSITION:-error}"
  SESSION_EXIT_CODE="${SESSION_EXIT_CODE:-$ec}"
  [ "$SESSION_EXIT_CODE" -eq 0 ] && SESSION_EXIT_CODE=1
  SESSION_EMITTED=1
  emit_and_exit
}
# Only use EXIT trap for unexpected paths; emit_and_exit sets SESSION_EMITTED.
trap '_cleanup_trap' EXIT

fail() {
  # fail <exit_code> <disposition> <text>
  SESSION_EXIT_CODE="${1:-1}"
  SESSION_DISPOSITION="${2:-error}"
  SESSION_TEXT="${3:-hq-agent-session: error}"
  SESSION_EMITTED=1
  emit_and_exit
}

# --- schema validation (request) ---------------------------------------------

validate_request_json() {
  local file="${1:-}"
  # Hand-rolled validation matching agent-session-request.schema.json so the
  # entrypoint has no runtime dependency on ajv/jsonschema.
  if ! jq -e . "$file" >/dev/null 2>&1; then
    return 1
  fi
  jq -e '
    def is_int: type == "number" and floor == .;
    (type == "object")
    and has("contractVersion") and has("agentUid") and has("companySlug")
    and has("channel") and has("convKey") and has("messageText")
    and has("provider") and has("sender")
    and (.contractVersion | is_int)
    and (.agentUid | type == "string" and length >= 1)
    and (.companySlug | type == "string" and length >= 1)
    and ((has("companySlugs") | not) or (
      (.companySlugs | type == "array" and length >= 1 and all(.[]; type == "string" and test("^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$")))
      and (.companySlugs[0] == .companySlug)
      and ((.companySlugs | unique | length) == (.companySlugs | length))
    ))
    and (.channel | type == "string"
        and (["slack","telegram","email","dm","job","task"] | index(.)) != null)
    and (.convKey | type == "string" and length >= 1)
    and (.messageText | type == "string")
    and (.provider | type == "string"
        and (["claude","codex","grok"] | index(.)) != null)
    and (.sender | type == "object" and (.verified | type == "boolean"))
    and (
      (keys - [
        "contractVersion","agentUid","companySlug","companySlugs","channel","convKey",
        "messageText","provider","sender","rehydration",
        "rehydrationTurnCount","project","directMention","laneId"
      ] | length) == 0
    )
    and (
      (has("rehydration") | not)
      or (.rehydration == null)
      or (.rehydration | type == "string")
    )
    and (
      (has("rehydrationTurnCount") | not)
      or (.rehydrationTurnCount | is_int and . >= 0)
    )
    and (
      (has("project") | not)
      or (.project | type == "string" and test("^[a-z0-9-]{1,64}$"))
    )
    and (
      (has("directMention") | not)
      or (.directMention | type == "boolean")
    )
    and (
      (has("laneId") | not)
      or (.laneId | type == "string" and test("^[A-Za-z0-9_-]{1,160}$"))
    )
  ' "$file" >/dev/null 2>&1
}

# hq-cli persists worker envelopes at
# workspace/lanes-runs/<laneId>/envelopes/<sequence>.json. Read only the
# numerically newest sequenced envelope; unsequenced filenames are ignored.
# A newer envelope without a terminal decision intentionally returns no result.
session_read_lane_decision() {
  local LC_ALL=C
  local root="${1:-}" lane_id="${2:-}" dir file sequence latest_sequence="" latest_file="" candidate
  case "$lane_id" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac
  [ -n "$root" ] || return 1
  dir="$root/workspace/lanes-runs/$lane_id/envelopes"
  [ -d "$dir" ] || return 1
  for file in "$dir"/*.json; do
    [ -f "$file" ] || continue
    sequence="${file##*/}"
    sequence="${sequence%.json}"
    case "$sequence" in ''|*[!0-9]*) continue ;; esac
    while [[ "$sequence" == 0* && "$sequence" != 0 ]]; do sequence="${sequence#0}"; done
    if [ -z "$latest_file" ] \
      || [ "${#sequence}" -gt "${#latest_sequence}" ] \
      || { [ "${#sequence}" -eq "${#latest_sequence}" ] && [[ "$sequence" > "$latest_sequence" ]]; }; then
      latest_sequence="$sequence"
      latest_file="$file"
    fi
  done
  [ -n "$latest_file" ] || return 1
  candidate="$(jq -r '.last_envelope.decision // .decision // empty' "$latest_file" 2>/dev/null || true)"
  case "$candidate" in done|blocked|ask) printf '%s' "$candidate" ;; *) return 1 ;; esac
}

# Post-turn: collect artifacts + residual workspace writes into SESSION_* fields
session_finalize_writes() {
  local root="${1:-}" project_dir="${2:-}" start="${3:-}"
  [ -n "$root" ] || return 0
  case "$start" in ''|*[!0-9]*) start="$(date +%s 2>/dev/null || echo 0)" ;; esac
  SESSION_NON_DURABLE_JSON="$(session_collect_non_durable_writes "$root" "$start" 2>/dev/null || echo '[]')"
  if ! printf '%s' "${SESSION_NON_DURABLE_JSON}" | jq -e . >/dev/null 2>&1; then
    SESSION_NON_DURABLE_JSON='[]'
  fi
  if [ -n "$project_dir" ]; then
    SESSION_ARTIFACTS_JSON="$(session_collect_project_artifacts "$root" "$project_dir" "$start" 2>/dev/null || echo '[]')"
    if ! printf '%s' "${SESSION_ARTIFACTS_JSON}" | jq -e . >/dev/null 2>&1; then
      SESSION_ARTIFACTS_JSON='[]'
    fi
  fi
}

# --- main --------------------------------------------------------------------

main() {
  command -v jq >/dev/null 2>&1 || fail 1 error "hq-agent-session: jq is required"

  local req_file
  req_file="$(mktemp)"
  cat > "$req_file"
  SESSION_REQ_JSON="$req_file"

  if ! validate_request_json "$req_file"; then
    echo "hq-agent-session: invalid request" >&2
    fail 2 error "hq-agent-session: invalid request"
  fi

  # Extract fields
  local contract_version agent_uid company_slug channel conv_key message_text provider lane_id
  local company_slugs_json company_slugs_csv company_slug_item
  local project_field="" sender_verified="false" rehydration_block="" direct_mention="false"
  contract_version="$(jq -r '.contractVersion' "$req_file")"
  agent_uid="$(jq -r '.agentUid' "$req_file")"
  company_slug="$(jq -r '.companySlug' "$req_file")"
  company_slugs_json="$(jq -c '.companySlugs // [.companySlug]' "$req_file")"
  company_slugs_csv="$(jq -r '(.companySlugs // [.companySlug]) | join(",")' "$req_file")"
  channel="$(jq -r '.channel' "$req_file")"
  conv_key="$(jq -r '.convKey' "$req_file")"
  message_text="$(jq -r '.messageText' "$req_file")"
  provider="$(jq -r '.provider' "$req_file")"
  lane_id="$(jq -r '.laneId // empty' "$req_file")"
  SESSION_LANE_ID="$lane_id"
  project_field="$(jq -r '.project // empty' "$req_file")"
  # US-011: pass dispatch envelope to SessionStart as trusted spawn context.
  export HQ_SPAWN_COMPANY="$company_slug"
  export HQ_SPAWN_COMPANIES="$company_slugs_csv"
  export HQ_SPAWN_PROJECT="${project_field:-}"
  # Optional task on the request (forward-compat); empty when absent.
  _spawn_task="$(jq -r '.task // .taskId // empty' "$req_file" 2>/dev/null || true)"
  export HQ_SPAWN_TASK="${_spawn_task:-}"
  unset _spawn_task
  if [ "$(jq -r '.sender.verified' "$req_file")" = "true" ]; then
    sender_verified="true"
  else
    sender_verified="false"
  fi
  rehydration_block="$(jq -r '.rehydration // empty' "$req_file")"
  # ABSENT is not false. A sender that predates this field carries no opinion,
  # and an absent opinion must never be rendered as "stay silent" -- that
  # silences every turn until the sender catches up (live regression 2026-07-26,
  # caught between the hq-core release and toolset delivery of the sender).
  direct_mention="$(jq -r 'if has("directMention") then (.directMention | tostring) else "unknown" end' "$req_file")"
  case "$direct_mention" in true|false) ;; *) direct_mention="unknown" ;; esac
  SESSION_CONTRACT_VERSION="$contract_version"

  # US-411: assembly phase timing (default budget 20000ms)
  session_timing_init

  # Resolve HQ root (exit 3). Capture rc before `if !` inverts status.
  local root rc=0
  root="$(session_resolve_root)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    fail "$rc" error "hq-agent-session: HQ root resolution failed"
  fi
  SESSION_HQ_ROOT="$root"

  # Contract version admission (exit 5) — before hooks/provider
  rc=0
  session_admit_contract_version "$root" "$contract_version" || rc=$?
  if [ "$rc" -ne 0 ]; then
    local supported="${SESSION_SUPPORTED_VERSION:-1}"
    fail 5 error "CONTRACT_VERSION_TOO_NEW: request contractVersion=$contract_version exceeds supported=$supported on this box"
  fi
  # Response contractVersion is the request's (or supported — schema says integer; use request)
  SESSION_CONTRACT_VERSION="$contract_version"

  # Company resolution (exit 6) — exact slug only; sender.verified ignored for scope
  local company_dir
  rc=0
  company_dir="$(session_resolve_company_dir "$root" "$company_slug")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    fail 6 error "hq-agent-session: company refused: $company_slug"
  fi
  SESSION_COMPANY_DIR="$company_dir"
  while IFS= read -r company_slug_item; do
    [ "$company_slug_item" = "$company_slug" ] && continue
    rc=0
    session_resolve_company_dir "$root" "$company_slug_item" >/dev/null || rc=$?
    if [ "$rc" -ne 0 ]; then
      fail 6 error "hq-agent-session: company refused in companySlugs"
    fi
  done < <(jq -r '.[]' <<< "$company_slugs_json")

  # US-408 / US-407: resolve project dir (fail closed on invalid slug)
  local project_dir
  rc=0
  project_dir="$(session_resolve_project_dir "$root" "$company_slug" "$project_field" "$conv_key")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    fail 1 error "hq-agent-session: project resolution failed for company=$company_slug"
  fi
  SESSION_PROJECT_DIR="$project_dir"
  export HQ_SESSION_PROJECT_DIR="$project_dir"

  # runId + runDir
  local run_id run_dir
  run_id="run-$(date -u +%Y%m%dT%H%M%SZ)-$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
  [ -n "$run_id" ] || run_id="run-$$-$RANDOM"
  SESSION_RUN_ID="$run_id"
  run_dir="${HOME:-${TMPDIR:-/tmp}}/.hq/agent-session/${run_id}"
  mkdir -p "$run_dir"
  chmod 700 "$run_dir"
  SESSION_RUN_DIR="$run_dir"

  # Epoch for residual-write detection (before any turn-side effects)
  SESSION_RUN_START_EPOCH="$(date +%s 2>/dev/null || echo 0)"
  # Subtract 1s so files written in the same second as start are still "newer"
  # on filesystems with 1s mtime resolution (common on macOS).
  case "${SESSION_RUN_START_EPOCH}" in
    ''|*[!0-9]*) SESSION_RUN_START_EPOCH=0 ;;
    *) SESSION_RUN_START_EPOCH=$((SESSION_RUN_START_EPOCH - 1)) ;;
  esac

  # Export the three watcher-parity variables
  export HQ_ROOT="$root"
  export HQ_AGENT_COMPANY_DIR="$company_dir"
  export CLAUDE_PROJECT_DIR="$root"

  # Persist request for adapters/hooks
  cp "$req_file" "$run_dir/request.json"

  # ── US-411 phases: system-prompt ──────────────────────────────────────────
  session_timing_begin system-prompt
  local bytes
  bytes="$(session_assemble_system_prompt "$root" "$company_slug" "$channel" "$run_dir/system.txt")"
  SESSION_SYSTEM_PROMPT_BYTES="$bytes"
  # user.txt: untrusted channel payload only (contract destination rule)
  session_write_user_txt "$message_text" "$run_dir/user.txt"
  # US-412: all brief constants (preambles, posture, voice, formatting) → system.txt
  session_append_brief_posture "$root" "$channel" "$sender_verified" "$run_dir/system.txt" || true
  # Reply contract — PREPENDED to the head of the prompt for enforced providers
  # (see session_append_reply_contract). Deliberately NOT a mirrored brief
  # constant: this is the session's own wire protocol, not voice/posture shared
  # with the hq-pro direct path, so it must not ride the 13-constant fixture set.
  session_append_reply_contract "$provider" "$run_dir/system.txt" || true
  # Tell the model whether THIS turn was a direct @-mention. Without it, an
  # instruction like "only reply when I @ you" is unfollowable: the rehydrated
  # thread shows the stand-down order but nothing says the current message
  # satisfies it, so the agent stays silent when it was in fact addressed
  # (observed live 2026-07-26). Channel and trust distinguish an inherently
  # addressed verified DM from an unmentioned turn in a followed channel.
  session_append_mention_posture "$direct_mention" "$run_dir/system.txt" "$channel" "$sender_verified" "$conv_key" || true
  # Keep the live status line meaningful — see session_append_status_notes.
  session_append_status_notes "$run_dir/system.txt" || true
  session_timing_end

  # ── policy ────────────────────────────────────────────────────────────────
  session_timing_begin policy
  session_policy_inject "$root" "$company_slug" "$run_dir" "$message_text" >/dev/null || true
  session_timing_end

  # ── skill-catalog ─────────────────────────────────────────────────────────
  session_timing_begin skill-catalog
  local compact_skill_catalog=false
  if command -v node >/dev/null 2>&1 \
    && [ -f "$root/core/scripts/setup-path-flag.cjs" ]; then
    compact_skill_catalog="$(HQ_ROOT="$root" HQ_COMPANY_SLUG="$company_slug" \
      HQ_CLI_BIN="${HQ_CLI_BIN:-$(command -v hq 2>/dev/null || true)}" \
      node "$root/core/scripts/setup-path-flag.cjs" --key core.agent-session-skill-catalog-compact --default false --require-company-uid --context 'HQ agent session skill catalog')" \
      || compact_skill_catalog=false
  fi
  case "$compact_skill_catalog" in true) ;; *) compact_skill_catalog=false ;; esac
  session_skill_catalog_build "$root" "$company_slug" >/dev/null || true
  session_skill_catalog_append "$run_dir" "$company_slug" "$compact_skill_catalog" || true
  session_skill_dispatch "$run_dir" "$message_text" || true
  session_timing_end

  # ── worker-catalog (placeholder until worker materialization lands) ───────
  session_timing_begin worker-catalog
  : # no-op: worker catalog not yet assembled in-process
  session_timing_end

  # ── rehydrate ─────────────────────────────────────────────────────────────
  session_timing_begin rehydrate
  session_append_rehydration "$run_dir/user.txt" "$rehydration_block" || true
  session_timing_end

  # US-408: durable-write guidance after skill-catalog (preserves section order)
  session_append_durable_guidance "$run_dir/system.txt" || true
  # Recency copy of the reply contract. MUST be the final append: primacy and
  # recency are the two positions a long-context model reliably attends to, and
  # a "reminder" that is not actually last buys nothing.
  session_append_reply_contract_reminder "$provider" "$run_dir/system.txt" || true

  # Refresh system prompt byte count after all system.txt appends
  if [ -f "$run_dir/system.txt" ]; then
    SESSION_SYSTEM_PROMPT_BYTES="$(wc -c < "$run_dir/system.txt" | tr -d '[:space:]')"
  fi

  # Unresolved /skill → clarify disposition (no provider call)
  if [ "${SESSION_SKILL_CLARIFY:-0}" = "1" ]; then
    local suggestions="${SESSION_SKILL_SUGGESTIONS:-}"
    local clarify_text
    if [ -n "$suggestions" ]; then
      clarify_text="Unknown skill /${SESSION_SKILL_NAME:-}. Did you mean: ${suggestions}?"
    else
      clarify_text="Unknown skill /${SESSION_SKILL_NAME:-}. No catalog matches."
    fi
    session_timing_finalize
    session_finalize_writes "$root" "$project_dir" "$SESSION_RUN_START_EPOCH"
    SESSION_DISPOSITION="clarify"
    SESSION_TEXT="$clarify_text"
    SESSION_EXIT_CODE=0
    SESSION_EMITTED=1
    emit_and_exit
  fi

  # Session meta bootstrap + verify before hooks
  session_bootstrap_meta "$root" "$run_id" "$company_slug" "${project_field:-}" "${HQ_SPAWN_TASK:-}"
  # Ensure `hq-session.sh get company` works (AC18): write company: key
  local meta_file="$root/workspace/sessions/$run_id/meta.yaml"
  if [ -f "$meta_file" ] && ! grep -q '^company:' "$meta_file"; then
    printf 'company: %s\n' "$company_slug" >> "$meta_file"
  fi
  # Pin the verify to this run: hq-session.sh resolves "current session" from the
  # process environment, which names the parent when an agent session is spawned
  # from inside another session.
  session_verify_company "$root" "$company_slug" "$run_id" >/dev/null

  # ── hooks ─────────────────────────────────────────────────────────────────
  session_timing_begin hooks
  local hook_rc=0
  SESSION_HOOK_BLOCKED_BY=""
  set +e
  session_run_hook "$root" "SessionStart" "$run_id" "" >/dev/null
  hook_rc=$?
  set -e
  if [ "$hook_rc" -eq 2 ]; then
    SESSION_BLOCKED_BY="${SESSION_HOOK_BLOCKED_BY:-SessionStart}"
    session_timing_end
    session_timing_finalize
    session_finalize_writes "$root" "$project_dir" "$SESSION_RUN_START_EPOCH"
    fail 0 no_reply "blocked by hook: ${SESSION_BLOCKED_BY}"
  elif [ "$hook_rc" -ne 0 ]; then
    echo "hq-agent-session: SessionStart hook exit $hook_rc (continuing)" >&2
  fi

  set +e
  session_run_hook "$root" "UserPromptSubmit" "$run_id" "$message_text" >/dev/null
  hook_rc=$?
  set -e
  if [ "$hook_rc" -eq 2 ]; then
    SESSION_BLOCKED_BY="${SESSION_HOOK_BLOCKED_BY:-UserPromptSubmit}"
    session_timing_end
    session_timing_finalize
    session_finalize_writes "$root" "$project_dir" "$SESSION_RUN_START_EPOCH"
    fail 0 no_reply "blocked by hook: ${SESSION_BLOCKED_BY}"
  elif [ "$hook_rc" -ne 0 ]; then
    echo "hq-agent-session: UserPromptSubmit hook exit $hook_rc (continuing)" >&2
  fi
  # updatedInput replaces user.txt
  if [ -n "${SESSION_HOOK_UPDATED_INPUT:-}" ]; then
    printf '%s' "$SESSION_HOOK_UPDATED_INPUT" > "$run_dir/user.txt"
  fi
  session_timing_end

  # Finalize assembly timing before provider dispatch (report-and-continue)
  session_timing_finalize

  # US-408: resume support flag (matrix-aligned) even on skip-provider path
  SESSION_RESUME_SUPPORTED="$(session_resume_supported "$provider")"

  # Provider dispatch (skip when requested by tests)
  if [ "${HQ_AGENT_SESSION_SKIP_PROVIDER:-0}" = "1" ]; then
    SESSION_SYSTEM_PROMPT_MODE="${SESSION_SYSTEM_PROMPT_MODE:-}"
    SESSION_PROVIDER_TEXT="(provider skipped)"
    session_finalize_writes "$root" "$project_dir" "$SESSION_RUN_START_EPOCH"
    SESSION_DISPOSITION="reply"
    SESSION_TEXT="$SESSION_PROVIDER_TEXT"
    SESSION_EXIT_CODE=0
    SESSION_EMITTED=1
    emit_and_exit
  fi

  # Keep agent-status writes and heartbeat writes on separate files. The relay
  # forwards provider status into the supervisor-owned path while it runs.
  session_heartbeat_configure "$run_dir"

  # US-408: load prior session id for this convKey+provider (if any)
  local resume_id=""
  resume_id="$(session_resume_read "$conv_key" "$provider" 2>/dev/null || true)"
  export HQ_AGENT_SESSION_RESUME_ID="${resume_id:-}"

  # Claude: plumb transcript path capture file for session-id harvest
  local transcript_path_file=""
  if [ "$provider" = "claude" ]; then
    transcript_path_file="$run_dir/claude-transcript.path"
    : > "$transcript_path_file"
    export HQ_AGENT_CLAUDE_TRANSCRIPT_PATH_FILE="$transcript_path_file"
  fi

  # US-013 / US-011: re-export the dispatch envelope immediately before the
  # child runtime so SessionStart hooks see HQ_SPAWN_* even if an intermediate
  # step unset them. hq-agent-session is invoked from a NON-login shell
  # (indigo-hq-agent-dispatch-login-shell-strips-env); keep these on the
  # process environment — never rely on a login profile to re-inject them.
  export HQ_SPAWN_COMPANY="$company_slug"
  export HQ_SPAWN_COMPANIES="$company_slugs_csv"
  export HQ_SPAWN_PROJECT="${project_field:-}"
  export HQ_SPAWN_TASK="${HQ_SPAWN_TASK:-}"

  local prov_out prov_rc=0
  set +e
  # Capture provider stdout via file, not command substitution: a provider
  # helper process that outlives the CLI (MCP server, updater) inherits the
  # substitution pipe and blocks the read forever. A file never blocks.
  # Because BOTH streams land in files, the supervisor sees nothing from this
  # process while the provider runs — the heartbeat is what keeps the turn
  # alive past the idle timeout.
  session_heartbeat_start
  session_provider_dispatch "$provider" "$run_dir" "$company_dir" \
    >"$run_dir/provider.stdout" 2>"$run_dir/provider.stderr"
  prov_rc=$?
  session_heartbeat_stop
  prov_out="$(session_read_provider_out "$run_dir" "$provider")"
  set -e

  if [ "$prov_rc" -eq 4 ]; then
    session_finalize_writes "$root" "$project_dir" "$SESSION_RUN_START_EPOCH"
    fail 4 error "hq-agent-session: unsupported provider: $provider"
  fi

  # Resume rejected → fresh session same turn + resumeFallback true.
  # A refusal (HQ_PROVIDER_REFUSED_RC) means the provider never started, so the
  # resume record is kept and the turn fails below.
  if [ "$prov_rc" -ne 0 ] && [ "$prov_rc" -ne "${HQ_PROVIDER_REFUSED_RC:-78}" ] \
    && [ -n "${resume_id:-}" ] && [ "${HQ_AGENT_SESSION_RENDER_ONLY:-0}" != "1" ]; then
    echo "hq-agent-session: resume rejected (exit $prov_rc); falling back to fresh session" >&2
    SESSION_RESUME_FALLBACK=1
    export HQ_AGENT_SESSION_RESUME_ID=""
    # Clear failed resume record so we do not thrash
    session_resume_delete "$(session_resume_path "$conv_key" 2>/dev/null || true)" 2>/dev/null || true
    if [ -n "$transcript_path_file" ]; then
      : > "$transcript_path_file"
    fi
    set +e
    session_heartbeat_start
    session_provider_dispatch "$provider" "$run_dir" "$company_dir" \
      >"$run_dir/provider.stdout" 2>"$run_dir/provider.stderr"
    prov_rc=$?
    session_heartbeat_stop
    prov_out="$(session_read_provider_out "$run_dir" "$provider")"
    set -e
  fi

  SESSION_SYSTEM_PROMPT_MODE="${SESSION_SYSTEM_PROMPT_MODE:-}"

  if [ "$prov_rc" -ne 0 ] && [ "${HQ_AGENT_SESSION_RENDER_ONLY:-0}" != "1" ]; then
    session_finalize_writes "$root" "$project_dir" "$SESSION_RUN_START_EPOCH"
    SESSION_TEXT="$(session_provider_failure_text "$run_dir" "$prov_rc" "$provider")"
    fail 1 error "$SESSION_TEXT"
  fi

  # Capture + persist session id for next turn (best-effort; never fail the turn)
  local new_sid=""
  if [ "$provider" = "claude" ] && [ -n "$transcript_path_file" ]; then
    new_sid="$(session_resume_capture_claude_session_id "$transcript_path_file" 2>/dev/null || true)"
  elif [ -n "${HQ_AGENT_SESSION_CAPTURED_ID:-}" ]; then
    # Test / adapter hook for non-claude providers
    new_sid="${HQ_AGENT_SESSION_CAPTURED_ID}"
  fi
  if [ -n "$new_sid" ]; then
    # Carry the conversation descriptor so a later sweep (idle reflection) can
    # start from the record and re-enter this conversation. Best-effort: a
    # descriptor failure must never cost us the resume id itself.
    session_resume_write "$conv_key" "$provider" "$new_sid" \
      "$(session_resume_descriptor "$conv_key" "$agent_uid" "$company_slug" "$channel" 2>/dev/null || true)" \
      2>/dev/null || true
  fi

  session_finalize_writes "$root" "$project_dir" "$SESSION_RUN_START_EPOCH"
  SESSION_DECISION="$(session_read_lane_decision "$root" "$lane_id" 2>/dev/null || true)"

  # Reply contract (dispatch-path parity). The DIRECT path in hq-pro tells the
  # model to emit {"action":"reply","text":…} | {"action":"no_reply"} and
  # validates it fail-closed. This path historically did neither — it set
  # disposition=reply and shipped the provider's ENTIRE stdout as the reply
  # body. Codex masked that by self-regulating; grok did not, and posted its
  # accumulated working narration into a channel with external members.
  #
  # Enforcement is PROVIDER-CONDITIONAL on purpose. Requiring the envelope from
  # every provider in one release would break every codex/claude agent the
  # moment it ships, since none emit it yet. Grok is gated now; the others keep
  # byte-identical behaviour until they are instructed and migrated too.
  if session_reply_contract_required "$provider"; then
    if ! session_reply_contract_apply "${prov_out:-}"; then
      # SALVAGE before degrade. The first turn did not satisfy the envelope, so
      # its raw output is about to ship as-is -- which is how planning preamble
      # glued to the answer leaked into a channel (Telegram, 2026-08). Before
      # falling back, attempt ONE strict reformat re-ask through the SAME gated
      # provider: feed it its own raw output and ask for only the final-answer
      # envelope, then re-validate. This is additive salvage -- it runs only on
      # the already-failed path, issues at most one extra call, and on any error
      # falls through to the exact raw behaviour below, so an answer is never
      # lost or truncated.
      if session_reply_contract_reformat "$provider" "$run_dir" "$company_dir" "${prov_out:-}"; then
        printf 'hq-agent-session: reply_contract_reformat_recovered provider=%s disposition=%s\n' \
          "$provider" "${SESSION_DISPOSITION:-reply}" >&2
      else
      # DEGRADE, never go silent.
      #
      # An earlier revision suppressed here. Measured on a live box: grok emits
      # the envelope on roughly 3 runs in 5 and simply answers in prose on the
      # rest. Suppressing turned those real answers into silence -- and silence
      # is not a safe default on this path, because a turn that delivers nothing
      # does not retire its inbound message, so the message is redelivered and
      # the agent loops on it (hq-pro#1589). A 60%-compliant provider became a
      # 60%-silent agent that never converges.
      #
      # So a missing envelope falls back to the provider's own output: exactly
      # the behaviour before the contract existed. The contract is an
      # IMPROVEMENT when honoured and a NO-OP when not -- it can never make the
      # agent worse than the day before it shipped. The stderr record drives
      # compliance measurement so the fallback rate is visible rather than
      # assumed.
      printf 'hq-agent-session: %s did not return the reply contract envelope; falling back to raw provider output (%s bytes)\n' \
        "$provider" "$(printf '%s' "${prov_out:-}" | wc -c | tr -d ' ')" >&2
      SESSION_DISPOSITION="reply"
      SESSION_TEXT="${prov_out:-}"
      fi
    fi
  elif [ "${channel:-}" = "job" ] && session_reply_contract_apply "${prov_out:-}" \
    && [ "${SESSION_DISPOSITION:-}" = "reply" ]; then
    # Scheduled jobs ask every provider for the outcome envelope (company-jobs.mjs
    # JOB_OUTCOME_INSTRUCTION). When it parses, SESSION_OUTCOME reaches the
    # runner, which records success only for outcome "complete". When it does
    # not parse, the raw output ships as before and the runner records the run
    # as failed with session_outcome_missing.
    :
  else
    SESSION_DISPOSITION="reply"
    SESSION_TEXT="${prov_out:-}"
    SESSION_OUTCOME=""
    SESSION_OUTCOME_REASON=""
  fi
  SESSION_EXIT_CODE=0
  SESSION_EMITTED=1
  emit_and_exit
}

main "$@"
