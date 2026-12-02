#!/usr/bin/env bash
# check-hq-hooks.sh — verify that the project hook configuration can load.
#
# This is deliberately a plain shell command, not a Claude hook: it remains
# available precisely when a Desktop or SDK runtime failed to load every hook.
#
# US-012: this script is now a thin wrapper over `hq doctor`. When a new-enough
# `hq` CLI is on PATH it maps `hq doctor --json` (scoped to the exact checks this
# script has always made — settings load and the policy-trigger ledger) back onto
# this command's PASS/FAIL header, its `HQ runtime enforcement:` line, and its 0/2
# exit codes, so existing callers and the personal-context.md app/SDK instruction
# keep working unchanged. It DEGRADES GRACEFULLY: when `hq` is absent or too old
# to have `hq doctor`, it falls back to the inline implementation below rather
# than failing — this checker has to stay useful precisely when the toolchain is
# suspect.
#
# Usage:
#   bash core/scripts/check-hq-hooks.sh [--root <hq-root>] [--require-ledger] [--session-id <id>]

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: check-hq-hooks.sh [--root <hq-root>] [--require-ledger] [--session-id <id>]

Checks the tracked project settings required for HQ hooks. --require-ledger
also verifies that a policy-trigger ledger exists after a real session. This
command is deliberately hook-independent: use it to make a missing
Claude Code SDK hook dispatch visible instead of silently assuming enforcement.
With --session-id, checks that exact session's ledger rather than any earlier
session's ledger. --session-id implies --require-ledger.

When a new-enough `hq` CLI is installed this delegates to `hq doctor`; otherwise
it runs an equivalent inline check.
EOF
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HQ_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
# Windows Git Bash chmod can leave NTFS DENY ACEs so this file's helpers
# exist but cannot be sourced. Try icacls before the required source.
if [ ! -r "$SCRIPT_DIR/lib/hook-command-scan.sh" ] && command -v icacls >/dev/null 2>&1; then
  _hq_scan_native="$SCRIPT_DIR"
  if command -v cygpath >/dev/null 2>&1; then
    _hq_scan_native="$(cygpath -w "$SCRIPT_DIR" 2>/dev/null || printf '%s' "$SCRIPT_DIR")"
  fi
  _hq_scan_user="${USERNAME:-${USER:-}}"
  icacls "$_hq_scan_native" /reset /T /C >/dev/null 2>&1 || true
  if [ -n "$_hq_scan_user" ]; then
    icacls "$_hq_scan_native" /remove:d "$_hq_scan_user" /T >/dev/null 2>&1 || true
    icacls "$_hq_scan_native" /grant:r "${_hq_scan_user}:(RX)" /T >/dev/null 2>&1 || true
  fi
  unset _hq_scan_native _hq_scan_user
fi
# shellcheck source=core/scripts/lib/hook-command-scan.sh
. "$SCRIPT_DIR/lib/hook-command-scan.sh"
# shellcheck source=core/scripts/lib/hq-cli-floor.sh
. "$SCRIPT_DIR/lib/hq-cli-floor.sh"
REQUIRE_LEDGER=0
SESSION_ID=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --root)
      [ "$#" -ge 2 ] || { echo "--root requires a path" >&2; usage >&2; exit 64; }
      HQ_ROOT="$2"
      shift 2
      ;;
    --require-ledger)
      REQUIRE_LEDGER=1
      shift
      ;;
    --session-id)
      [ "$#" -ge 2 ] || { echo "--session-id requires an id" >&2; usage >&2; exit 64; }
      SESSION_ID="$2"
      # The id becomes a file name under policy-trigger-state; reject anything
      # that could leave that directory or name a non-session file.
      # [[ =~ ]] tests the whole value; grep would accept a value whose first
      # line matches and whose later lines hold a path.
      if ! [[ "$SESSION_ID" =~ ^[A-Za-z0-9._-]+$ ]] \
         || ! printf '%s' "$SESSION_ID" | grep -q '[^.]'; then
        echo "--session-id must match ^[A-Za-z0-9._-]+\$ and not be only dots: $SESSION_ID" >&2
        usage >&2
        exit 64
      fi
      REQUIRE_LEDGER=1
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage >&2
      exit 64
      ;;
  esac
done

if [ ! -d "$HQ_ROOT" ]; then
  echo "HQ hook health: FAIL" >&2
  echo "  - HQ root does not exist: $HQ_ROOT" >&2
  exit 2
fi
HQ_ROOT="$(cd "$HQ_ROOT" && pwd -P)"

# A declared floor is a prerequisite for running this checker through hq-cli.
# Keep the failure in this script's normal one-line issue format so the inline
# fallback still reports the toolchain problem when the doctor cannot run.
CLI_FLOOR_ISSUES=()
check_cli_floor() {
  local required floor_status floor_message
  if required="$(hq_cli_floor_required "$HQ_ROOT")"; then
    if ! floor_message="$(hq_cli_floor_check check-hq-hooks.sh "$required" 2>&1)"; then
      CLI_FLOOR_ISSUES+=("$floor_message")
    fi
  else
    floor_status=$?
    if [ "$floor_status" -eq 2 ]; then
      CLI_FLOOR_ISSUES+=("core/core.yaml contains duplicate requiresHqCli keys")
    fi
  fi
}
check_cli_floor

# --- Runtime-aware recovery guidance ----------------------------------------
#
# The ledger ASSERTION itself is runtime-independent and stays byte-identical
# everywhere below: a present policy-trigger ledger => OBSERVED (exit 0), a
# missing one => NOT OBSERVED (exit 2). Only the *recovery guidance* differs by
# runtime.
#
# An agents-v2 (hermes) fleet box writes this SAME ledger through the SAME
# .claude hooks — dispatched by the on-box hq-agents-v2-hook-adapter.sh — but
# only during a live hermes turn (pre_llm_call, or a Bash pre_tool_call). So on
# such a box a freshly-provisioned tree legitimately has no ledger until the
# agent takes its first turn, and the Claude Desktop/SDK repair steps ("open the
# HQ root as the project", "settingSources: [project]") are wrong: they send the
# operator in a circle. Detect the box and print v2-appropriate steps instead.
#
# Detection (either signal): the runtime marker at
# ${HQ_RUNTIME_MARKER_FILE:-/var/lib/hq-agent/runtime.json} reads
# runtimeMode=="agents-v2" (written by activate-agents-v2.sh), OR the adapter is
# installed under the tree at .agents-v2-hooks/hq-agents-v2-hook-adapter.sh.
hq_runtime_mode() {
  local marker="${HQ_RUNTIME_MARKER_FILE:-/var/lib/hq-agent/runtime.json}"
  if [ -f "$marker" ] && command -v jq >/dev/null 2>&1 \
     && [ "$(jq -r '.runtimeMode // empty' "$marker" 2>/dev/null)" = "agents-v2" ]; then
    printf 'agents-v2'; return 0
  fi
  if [ -f "$HQ_ROOT/.agents-v2-hooks/hq-agents-v2-hook-adapter.sh" ]; then
    printf 'agents-v2'; return 0
  fi
  printf 'claude'
}

# The two-line explanation printed under "HQ runtime enforcement: NOT OBSERVED".
emit_runtime_off_explanation() {
  if [ "$(hq_runtime_mode)" = "agents-v2" ]; then
    echo "  The policy-trigger hook has not written a ledger yet this session. On an" >&2
    echo "  agents-v2 (hermes) box the on-box adapter writes this SAME ledger via the" >&2
    echo "  SAME .claude hooks, but only during a live turn — so a box with no live" >&2
    echo "  turn yet is expected to read NOT OBSERVED until the agent takes one." >&2
  elif [ "$(session_ledger_state)" = "stale" ]; then
    echo "  The policy-trigger ledger for session $SESSION_ID is stale (older than" >&2
    echo "  ${HQ_SESSION_LEDGER_MAX_AGE_MINUTES} minutes), so it does not show that this runtime dispatches" >&2
    echo "  hooks. Rerun this check right after a hook fires in this session." >&2
  elif any_ledger_present; then
    echo "  A policy-trigger ledger exists, but it could not be tied to this session" >&2
    echo "  (hq doctor did not recognize the host). Re-run with --session-id <this" >&2
    echo "  session's id> to check this session's ledger directly." >&2
  else
    echo "  The policy-trigger hook did not write a ledger in this session." >&2
    echo "  Some SDK hosts skip command hooks; the desktop app and terminal CLI dispatch them." >&2
  fi
}

# True when any policy-trigger ledger file exists under the tree.
any_ledger_present() {
  local dir="$HQ_ROOT/workspace/orchestrator/policy-trigger-state"
  [ -d "$dir" ] || return 1
  find "$dir" -type f -name '*.txt' -print -quit 2>/dev/null | grep -q .
}

# Minutes a --session-id ledger may age and still prove that the CURRENT runtime
# dispatches hooks. A session started in the CLI and resumed under an SDK host
# that skips hooks keeps the same id and an old ledger, so only a recently
# written ledger overrides hq doctor's refusal. Overridable (chiefly for tests).
HQ_SESSION_LEDGER_MAX_AGE_MINUTES="${HQ_SESSION_LEDGER_MAX_AGE_MINUTES:-15}"

# Prints fresh, stale, or missing for the exact --session-id ledger. The
# policy-trigger hook writes this file only when it runs in that session, so a
# fresh one proves hooks dispatched there regardless of which host hq doctor
# detected (feedback_a3c5913f: Claude desktop read as platform "unknown").
# find -mmin is the portable mtime test (BSD and GNU) this script already uses.
session_ledger_state() {
  local f="$HQ_ROOT/workspace/orchestrator/policy-trigger-state/$SESSION_ID.txt"
  if [ -z "$SESSION_ID" ] || [ ! -f "$f" ]; then
    printf 'missing'; return 0
  fi
  if find "$f" -prune -mmin "-${HQ_SESSION_LEDGER_MAX_AGE_MINUTES}" -print 2>/dev/null | grep -q .; then
    printf 'fresh'
  else
    printf 'stale'
  fi
}

# The trailing repair block printed on any FAIL.
emit_repair_guidance() {
  if [ "$(hq_runtime_mode)" = "agents-v2" ]; then
    cat >&2 <<'EOF'

This is an agents-v2 (hermes) fleet box. Hook enforcement runs through the
on-box adapter (.agents-v2-hooks/hq-agents-v2-hook-adapter.sh), which writes the
policy-trigger ledger through the same .claude hooks Claude Code uses — but only
on a live hermes turn (pre_llm_call, or a Bash pre_tool_call). To evidence the
ledger, drive one live turn and re-run this check right after it:

  1. Send the agent a live turn — a Slack @mention / DM, or `hq dm <agent>`.
  2. Re-run immediately afterward:
       bash core/scripts/check-hq-hooks.sh --root "$PWD" --require-ledger

If the ledger is still missing after a live turn, confirm the runtime is active
(runtimeMode=agents-v2 in /var/lib/hq-agent/runtime.json, the v2 unit up) and
that .agents-v2-hooks/hq-agents-v2-hook-adapter.sh is installed and executable.

If a SETTINGS issue is listed above (not the ledger), restore hook wiring
then re-check (do not rely on a second rescue alone — rescue is what
relocated the hooks):
  bash core/scripts/restore-hook-settings.sh
  bash core/scripts/check-hq-hooks.sh --root "$PWD"

If .claude/settings.json is missing:
  hq rescue -y --paths .claude
  bash core/scripts/restore-hook-settings.sh

See core/docs/hq/HOOKS-NOT-FIRING.md for the complete recovery procedure.
EOF
  else
    cat >&2 <<'EOF'

Repair emptied or relocated hook wiring without another rescue pass:
  bash core/scripts/restore-hook-settings.sh
  bash core/scripts/check-hq-hooks.sh --root "$PWD"

If .claude/settings.json is missing, restore the released .claude tree first:
  hq rescue -y --paths .claude
  bash core/scripts/restore-hook-settings.sh

For Claude Desktop, open the HQ root itself as the project (not a parent or a
child folder), then start a new session.

For an SDK launch, set both project root and settings source:
  const hqRoot = "/absolute/path/to/HQ";
  query({ prompt: "...", options: { cwd: hqRoot, settingSources: ["project"] } });

After a real terminal CLI session, verify that the policy-trigger hook ran:
  bash core/scripts/check-hq-hooks.sh --root "$PWD" --require-ledger

See core/docs/hq/HOOKS-NOT-FIRING.md for the complete recovery procedure.
EOF
  fi
}

# --- agents-v2 self-attestation ---------------------------------------------
#
# `hq doctor` classifies the hermes fleet host as platform "unknown" and, being
# conservative, refuses to self-attest hook enforcement there — its
# hooks.runtime.enforcement check reports non-PASS ("host platform is unknown,
# so whether hooks actually dispatched this session cannot be verified") even
# when the on-box adapter has provably written the policy-trigger ledger through
# the same .claude hooks. That surfaced live on a v2.17 canary (A5-SMOKE,
# 2026-09-05): a fresh, populated ledger + a fully wired runtime still read NOT
# OBSERVED because the checker relayed the doctor's host-unknown verdict verbatim.
#
# On an agents-v2 box the ledger IS the proof of dispatch, so grant OBSERVED
# when — and only when — all three hold:
#   1. the runtime is agents-v2 (hq_runtime_mode, the SAME detection the
#      guidance uses: runtime marker or the on-box adapter under the tree),
#   2. the agents-v2 runtime actually wires the on-box adapter (see
#      hq_runtime_config_wires_v2_adapter), and
#   3. a policy-trigger ledger exists — the exact session's when --session-id is
#      given, otherwise any ledger modified within the freshness window, so a
#      long-dead tree cannot self-attest off a stale file.
# hq_runtime_mode must return agents-v2 first, so this never changes the verdict
# for any non-agents-v2 host: the default Claude-CLI path stays byte-identical.

# Hours a ledger may age and still evidence a live turn when no exact
# --session-id is given. Overridable (chiefly for tests).
HQ_V2_LEDGER_MAX_AGE_HOURS="${HQ_V2_LEDGER_MAX_AGE_HOURS:-24}"

# Default path to the agents-v2 runtime (hermes) config whose `hooks:` block
# wires the on-box adapter into every lifecycle event (rendered by
# provision/render-config.sh to ~/.hermes/config.yaml). Overridable chiefly for
# tests, mirroring HQ_RUNTIME_MARKER_FILE.
HQ_HERMES_CONFIG_FILE="${HQ_HERMES_CONFIG_FILE:-$HOME/.hermes/config.yaml}"

# True when the agents-v2 runtime actually wires the on-box hook adapter.
#
# The wiring lives in the RUNTIME's hook config, not .claude/settings.json. On a
# real box the v2 runtime's shell-hook dispatcher (agent/shell_hooks.py) reads a
# `hooks:` block from ~/.hermes/config.yaml with one entry per lifecycle event,
# each invoking hq-agents-v2-hook-adapter.sh; the adapter in turn READS
# .claude/settings.json (via hook-adapter-core.sh) to fan out to the classic
# .claude/hooks set. So .claude/settings.json never NAMES the adapter — it wires
# the classic hook-gate.sh hooks — and grepping it for the adapter always fails.
# Verified on the v2.17 canary (i-0277243ad3aed8109, 2026-09-05): settings.json
# had 0 adapter refs / 94 hook-gate.sh refs, while ~/.hermes/config.yaml wired
# the adapter across 7 events. Require BOTH the adapter installed under the tree
# AND the runtime config invoking it.
hq_runtime_config_wires_v2_adapter() {
  [ -f "$HQ_ROOT/.agents-v2-hooks/hq-agents-v2-hook-adapter.sh" ] || return 1
  local cfg="$HQ_HERMES_CONFIG_FILE"
  [ -f "$cfg" ] || return 1
  grep -q 'hq-agents-v2-hook-adapter\.sh' "$cfg" 2>/dev/null
}

# True when a policy-trigger ledger evidencing a live agents-v2 turn is present:
# the exact session's ledger when --session-id is given (freshness is implied by
# the session identity), otherwise any ledger modified within the freshness
# window so stale evidence cannot self-attest.
hq_v2_ledger_present() {
  local dir="$HQ_ROOT/workspace/orchestrator/policy-trigger-state"
  [ -d "$dir" ] || return 1
  if [ -n "$SESSION_ID" ]; then
    [ -f "$dir/$SESSION_ID.txt" ]
    return
  fi
  local max_min=$(( HQ_V2_LEDGER_MAX_AGE_HOURS * 60 ))
  find "$dir" -type f -name '*.txt' -mmin "-${max_min}" -print -quit 2>/dev/null \
    | grep -q .
}

# All three agents-v2 self-attestation conditions. Used only to GRANT OBSERVED
# to a hermes box that hq doctor leaves host-unknown; never to withhold it.
agents_v2_attested() {
  [ "$(hq_runtime_mode)" = "agents-v2" ] || return 1
  hq_runtime_config_wires_v2_adapter || return 1
  hq_v2_ledger_present || return 1
}

# --- Modern path: delegate to `hq doctor` -----------------------------------
#
# The doctor is a strict superset of this checker (Codex/Grok parity, exec bits,
# three-profile membership, fixture coverage) and reports the tree's known Codex
# drift as FAIL on an otherwise-healthy tree. Adopting its whole verdict would
# break every existing caller, so the wrapper maps only the SCOPED slice that
# corresponds to this checker's original checks: settings load (present, valid
# JSON, no word-splitting $CLAUDE_PROJECT_DIR, referenced scripts exist) and,
# under --require-ledger, the policy-trigger ledger. This mapping is the shell
# twin of deriveCheckHqHooksVerdict() in hq-cli's src/lib/doctor/compat.ts; the
# agreement test there pins the two together.

# `hq doctor` reports whether settings.json is present and parseable, but older
# shipped CLIs deliberately do not fail that check when every event array is
# empty. This command is the hook-independent proof users are told to trust,
# so it owns the minimum dispatch assertion instead of depending on a
# versioned doctor check id. Keep this separate from run_inline(): both the
# doctor and fallback paths must reject a settings file with no executable
# SessionStart or PreToolUse command hook.
REQUIRED_COMMAND_HOOK_ISSUES=()
check_required_command_hooks() {
  local settings="$HQ_ROOT/.claude/settings.json" event

  # File presence, JSON validity, and the availability of jq retain their
  # established diagnoses in the doctor or inline paths below. Only make the
  # extra assertion once the document is inspectable.
  [ -f "$settings" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  jq empty "$settings" >/dev/null 2>&1 || return 0

  for event in SessionStart PreToolUse; do
    if ! jq -e --arg event "$event" '
      [
        .hooks[$event][]?.hooks[]?
        | select(.type == "command" and (.command | type == "string") and (.command | length > 0))
      ] | length > 0
    ' "$settings" >/dev/null 2>&1; then
      REQUIRED_COMMAND_HOOK_ISSUES+=("${event} has no command hook in .claude/settings.json")
    fi
  done

  # restore-hook-settings.sh used to rewrite Stop to master-hook.sh only and
  # drop the shipped waiter. SessionStart/PreToolUse still passed, so this
  # checker stayed green. Require the waiter when the script ships.
  if [ -f "$HQ_ROOT/.claude/hooks/hq-monitor-session-hook.sh" ]; then
    if ! jq -e '
      [
        .hooks.Stop[]?.hooks[]?
        | select(.type == "command"
                 and (.command | type == "string")
                 and (.command | contains("hq-monitor-session-hook.sh"))
                 and (.command | endswith(" wait"))
                 and .asyncRewake == true
                 and .timeout == 86400)
      ] | length > 0
    ' "$settings" >/dev/null 2>&1; then
      REQUIRED_COMMAND_HOOK_ISSUES+=("Stop is missing the hq-monitor-session-hook.sh wait command (asyncRewake, timeout 86400) in .claude/settings.json")
    fi
  fi
}

check_required_command_hooks

DIRECT_REGISTRY_HOOK_ISSUES=()
check_direct_registry_hooks() {
  local registry="$HQ_ROOT/.claude/hooks/hook-registry.json" file label ids id
  [ -f "$registry" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  if ! jq empty "$registry" >/dev/null 2>&1; then
    DIRECT_REGISTRY_HOOK_ISSUES+=(".claude/hooks/hook-registry.json is not valid JSON; direct hook duplicates could not be checked")
    return 0
  fi
  for file in "$HQ_ROOT/.claude/settings.json" "$HQ_ROOT/.claude/settings.local.json"; do
    [ -f "$file" ] || continue
    jq empty "$file" >/dev/null 2>&1 || continue
    case "$file" in */settings.json) label=".claude/settings.json" ;; *) label=".claude/settings.local.json" ;; esac
    # jq 1.6 treats `$label` as a reserved word (`label $x | break $x`).
    # Bind a different name so Anaconda jq 1.6 can compile this filter.
    if ! ids="$(jq -r --slurpfile reg "$registry" --arg file_label "$label" '
      .hooks // {} | to_entries[] as $event_entry
      | $event_entry.key as $event
      | [ $reg[0].hooks[$event] // [] | .. | objects
          | select((.id | type) == "string" and (.script | type) == "string") | {id, script} ] as $rows
      | [ $event_entry.value[]?.hooks[]?.command? | select(type == "string") as $cmd
          | $rows[] as $row
          | select(($cmd | contains($row.script))
              or (($cmd | contains("hook-gate.sh")) and ($cmd | contains($row.id))))
          | $row.id ] | unique[] | "\($file_label) re-registers registry hook id \(.)"
    ' "$file" 2>&1)"; then
      DIRECT_REGISTRY_HOOK_ISSUES+=("$label could not be checked for registry duplicates: $ids")
      continue
    fi
    if [ -n "$ids" ]; then
      while IFS= read -r id; do [ -n "$id" ] && DIRECT_REGISTRY_HOOK_ISSUES+=("$id"); done <<EOF
$ids
EOF
    fi
  done
}
check_direct_registry_hooks

# Rescue relocates master-hook.sh into settings.local.json and can empty
# settings.json (feedback 2282). Claude Code unions the overlay, so doctor
# still PASSed while the release contract was broken — and deleting the
# local hooks key then disabled every hook. Fail when the overlay carries
# the shipped dispatcher, even if settings.json still has a command hook.
LOCAL_HOOK_SHADOW_ISSUES=()
check_local_hook_shadow() {
  local local_settings="$HQ_ROOT/.claude/settings.local.json"

  [ -f "$local_settings" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  jq empty "$local_settings" >/dev/null 2>&1 || return 0

  # With the hook-engine-launcher flag on, the shipped dispatcher is the pinned
  # engine in exec form ({command: ~/.hq/bin/hq-hook/<semver>/..., args: [...]})
  # or portable stable shell command; fail when settings.local.json carries it.
  if jq -e '
    [
      .hooks | .. | objects | select((.command? | type) == "string")
      | select(
          ((.args | type) == "array"
            and (.command | test("[\\\\/]\\.hq[\\\\/]+bin[\\\\/]+hq-hook[\\\\/]+")))
          or ((.command | contains("/.hq/bin/hq-hook/stable/"))
            and (.command | contains("run --host claude")))
        )
    ] | length > 0
  ' "$local_settings" >/dev/null 2>&1; then
    LOCAL_HOOK_SHADOW_ISSUES+=(".claude/settings.local.json shadows project hook registrations with hq-hook")
  fi

  # A second, quieter failure of the same relocate: the overlay keeps the
  # pre-consolidation per-hook `hook-gate.sh <id>` lines while settings.json
  # routes through hq-hook, whose registry dispatches those same ids.
  # Claude Code unions both files, so every such hook fires twice per event:
  # doubled policy reminders, doubled startup context, doubled latency.
  local registry="$HQ_ROOT/.claude/hooks/hook-registry.json"
  [ -f "$registry" ] || return 0
  grep -Eq '\.hq[\\/]+bin[\\/]+hq-hook[\\/]+' "$HQ_ROOT/.claude/settings.json" 2>/dev/null || return 0
  local dup_count
  dup_count="$(jq -r --slurpfile reg "$registry" '
    ([$reg[0].hooks // {} | .. | objects | .id? | select(type == "string")] | unique) as $ids
    | [ .hooks // {} | .. | objects | .command?
        | select(type == "string")
        | capture("hook-gate\\.sh\"? +(?<id>[A-Za-z0-9._-]+)") | .id
        | select(. as $i | $ids | index($i)) ]
    | length' "$local_settings" 2>/dev/null || echo 0)"
  if [ "${dup_count:-0}" -gt 0 ] 2>/dev/null; then
    LOCAL_HOOK_SHADOW_ISSUES+=(".claude/settings.local.json re-registers $dup_count hook(s) that hq-hook already dispatches, so each fires twice per event")
  fi
}
check_local_hook_shadow

# Keep this legacy diagnostic wording for the active-run guard. Its call site is
# part of the shared helper map below, so its check form stays in one place.
GUARD_HELPER_ISSUES=()
check_helper_cli_floor() {
  local helper="$1" helper_name helper_file floor floor_message
  helper_file="$HQ_ROOT/$helper"
  floor="$(sed -nE 's/^[[:space:]]*hq_cli_floor_check[[:space:]]+"[^"]+"[[:space:]]+"([^"]+)".*/\1/p' "$helper_file" | head -1)"
  [ -n "$floor" ] || return 0
  helper_name="${helper##*/}"
  if ! floor_message="$(hq_cli_floor_check "$helper_name" "$floor" 2>&1)"; then
    printf '%s\n' "$floor_message"
    return 1
  fi
  return 0
}

# Wave 8 helpers are called from hook files registered in hook-registry.json
# or from the event-directory hooks under core/hooks/. Keep the mapping here in
# sync with core/docs/hq/hook-helper-contract.md. The checker remains usable
# without hq because it calls the same sourced F1 floor check only for a helper
# that contains a generated-forwarder floor call.
HOOK_HELPER_ISSUES=()
hook_helper_is_registered() {
  local hook="$1" registry="$HQ_ROOT/.claude/hooks/hook-registry.json"
  case "$hook" in
    .claude/hooks/*|core/scripts/migrate-policy-triggers.sh)
      [ -r "$registry" ] && jq -e --arg script "$hook" \
        'any(.. | objects; .script? == $script)' "$registry" >/dev/null 2>&1
      ;;
    core/hooks/*)
      # Event-directory hooks are registered by their event subdirectory.
      [ -f "$HQ_ROOT/$hook" ]
      ;;
    *) return 1 ;;
  esac
}

check_hook_helpers() {
  local hook helper call_form helper_file floor_message
  while IFS='|' read -r hook helper call_form; do
    [ -n "$hook" ] && [ -n "$helper" ] && [ -n "$call_form" ] || continue
    case "$call_form" in
      exec|bash|guard) ;;
      *) HOOK_HELPER_ISSUES+=("hook helper map has an invalid call form for $hook -> $helper: $call_form"); continue ;;
    esac
    if [ "$hook" = ".claude/hooks/block-on-active-run.sh" ]; then
      # Preserve the older guard check's registration rule: the guard helper is
      # required whenever that hook file ships, even if its registry is absent.
      [ -f "$HQ_ROOT/$hook" ] || continue
    else
      hook_helper_is_registered "$hook" || continue
    fi
    helper_file="$HQ_ROOT/$helper"
    if [ ! -f "$helper_file" ]; then
      if [ "$hook" = ".claude/hooks/block-on-active-run.sh" ] && [ "$helper" = "core/scripts/repo-run-registry.sh" ]; then
        GUARD_HELPER_ISSUES+=("guard helper $helper is missing or not executable, so the active-run guard allows every edit")
      else
        HOOK_HELPER_ISSUES+=("hook $hook cannot run helper $helper because it is missing")
      fi
      continue
    fi
    # `bash <file>` works without the executable bit. Presence-only guards do
    # not execute the helper, so neither mode nor its CLI floor affects them.
    if [ "$call_form" = "exec" ] && [ ! -x "$helper_file" ]; then
      if [ "$hook" = ".claude/hooks/block-on-active-run.sh" ] && [ "$helper" = "core/scripts/repo-run-registry.sh" ]; then
        GUARD_HELPER_ISSUES+=("guard helper $helper is missing or not executable, so the active-run guard allows every edit")
      else
        HOOK_HELPER_ISSUES+=("hook $hook cannot run helper $helper because it is not executable")
      fi
      continue
    fi
    [ "$call_form" != "guard" ] || continue
    if ! floor_message="$(check_helper_cli_floor "$helper" 2>&1)"; then
      if [ "$hook" = ".claude/hooks/block-on-active-run.sh" ] && [ "$helper" = "core/scripts/repo-run-registry.sh" ]; then
        GUARD_HELPER_ISSUES+=("guard helper $helper cannot run: $floor_message")
      else
        HOOK_HELPER_ISSUES+=("hook $hook cannot run helper $helper: $floor_message")
      fi
    fi
done <<'EOF'
# CALL_SITE_MAP_START
.claude/hooks/block-on-active-run.sh|core/scripts/repo-run-registry.sh|exec
.claude/hooks/check-repo-active-runs.sh|core/scripts/repo-run-registry.sh|exec
.claude/hooks/hq-auto-acl-suggest.sh|core/scripts/share-suggestion-state.sh|exec
.claude/hooks/inject-policy-on-trigger.sh|core/scripts/derive-trigger-facts.sh|bash
.claude/hooks/inject-policy-on-trigger.sh|core/scripts/eval-trigger.sh|guard
.claude/hooks/journal-due.sh|core/scripts/session-journal.sh|exec
.claude/hooks/journal-precompact.sh|core/scripts/session-journal.sh|exec
.claude/hooks/native-plan-project-sync.sh|core/scripts/session-project.sh|exec
.claude/hooks/repair-stale-review-base.sh|core/scripts/detect-stale-review-base.sh|bash
.claude/hooks/session-title.sh|core/scripts/session-title.sh|exec
.claude/hooks/session-title.sh|core/scripts/session-title-config.sh|guard
.claude/hooks/validate-policy-frontmatter.sh|core/scripts/eval-trigger.sh|bash
.claude/hooks/migrate-policy-triggers-if-changed.sh|core/scripts/migrate-policy-triggers.sh|bash
core/scripts/migrate-policy-triggers.sh|core/scripts/migrate-policy-triggers.sh|exec
core/scripts/migrate-policy-triggers.sh|core/scripts/eval-trigger.sh|bash
core/hooks/SessionStart/35-work-mesh-session-start.sh|core/scripts/register-project.sh|bash
core/hooks/Stop/40-auto-acl-share-suggestion.sh|core/scripts/share-suggestion-state.sh|exec
core/hooks/Stop/50-after-turn-suggestions.sh|core/scripts/share-suggestion-state.sh|exec
# CALL_SITE_MAP_END
EOF
}
check_hook_helpers

# The `hq doctor --json` check ids that make up this checker's settings scope.
DOCTOR_SETTINGS_SCOPE='["hooks.settings-present","hooks.settings-valid-json","hooks.claude.settings-local-valid-json","hooks.claude.unquoted-project-dir","hooks.claude.script-missing"]'
DOCTOR_RUNTIME_CHECK_ID="hooks.runtime.enforcement"

# Every id above belongs to the doctor's `hooks` family, so that is the only
# family this wrapper needs run. Asking for the rest means paying for them and
# discarding every result: the per-company sync journal scan alone dominates a
# full run, while the hooks family is milliseconds. `hq reindex` invokes this
# checker on every pass, so the difference is felt on every agent turn.
#
# An `hq` too old to know `--only` exits non-zero on the unknown option, which
# try_doctor already treats as "use the inline fallback" — the same graceful
# degradation as an `hq` with no `doctor` at all.
DOCTOR_FAMILY_SCOPE="hooks"

# Render this checker's contract from a validated `hq doctor --json` document,
# scoped to the settings-load + ledger concerns, then exit. Mirrors
# deriveCheckHqHooksVerdict() in compat.ts.
render_from_doctor() {
  local json="$1"
  local settings_issues runtime_status runtime_message
  local AGENTS_V2_ATTESTED=0
  local -a issues=("${CLI_FLOOR_ISSUES[@]+"${CLI_FLOOR_ISSUES[@]}"}" "${REQUIRED_COMMAND_HOOK_ISSUES[@]+"${REQUIRED_COMMAND_HOOK_ISSUES[@]}"}" "${DIRECT_REGISTRY_HOOK_ISSUES[@]+"${DIRECT_REGISTRY_HOOK_ISSUES[@]}"}" "${LOCAL_HOOK_SHADOW_ISSUES[@]+"${LOCAL_HOOK_SHADOW_ISSUES[@]}"}" "${GUARD_HELPER_ISSUES[@]+"${GUARD_HELPER_ISSUES[@]}"}" "${HOOK_HELPER_ISSUES[@]+"${HOOK_HELPER_ISSUES[@]}"}")

  settings_issues="$(printf '%s' "$json" | jq -r --argjson scope "$DOCTOR_SETTINGS_SCOPE" '
    .results[]
    | select((.checkId as $c | $scope | index($c)) and (.status == "FAIL" or .status == "UNKNOWN"))
    | .message
  ')"
  runtime_status="$(printf '%s' "$json" | jq -r --arg id "$DOCTOR_RUNTIME_CHECK_ID" '
    first(.results[] | select(.checkId == $id) | .status) // empty
  ')"
  runtime_message="$(printf '%s' "$json" | jq -r --arg id "$DOCTOR_RUNTIME_CHECK_ID" '
    first(.results[] | select(.checkId == $id) | .message) // empty
  ')"

  if [ -n "$settings_issues" ]; then
    while IFS= read -r line; do
      [ -n "$line" ] && issues+=("$line")
    done <<EOF
$settings_issues
EOF
  fi

  local runtime_obs="NOT CHECKED"
  if [ "$REQUIRE_LEDGER" -eq 1 ]; then
    if [ "$runtime_status" = "PASS" ]; then
      runtime_obs="OBSERVED"
    elif agents_v2_attested; then
      # hq doctor leaves the hermes host platform-unknown and won't self-attest,
      # but the on-box adapter provably wrote the ledger through the same .claude
      # hooks. See agents_v2_attested(). Grant the identical OBSERVED verdict and
      # drop the doctor's host-unknown message rather than relaying it as a
      # failure.
      runtime_obs="OBSERVED"
      AGENTS_V2_ATTESTED=1
    elif [ "$(session_ledger_state)" = "fresh" ]; then
      # The exact session's ledger is direct proof that hooks ran in this
      # session. hq doctor may still refuse to attest because it does not
      # recognize the host (Claude desktop reads as "unknown"); do not relay
      # that as a failure when the ledger it is unsure about is present.
      runtime_obs="OBSERVED"
    else
      runtime_obs="NOT OBSERVED"
      if [ "$(session_ledger_state)" = "stale" ]; then
        issues+=("policy-trigger ledger for session $SESSION_ID is stale (older than ${HQ_SESSION_LEDGER_MAX_AGE_MINUTES} minutes); rerun after a hook fires")
      elif [ -n "$runtime_message" ]; then
        issues+=("$runtime_message")
      elif [ -n "$SESSION_ID" ]; then
        issues+=("policy-trigger ledger was not found for session $SESSION_ID under workspace/orchestrator/policy-trigger-state")
      else
        issues+=("policy-trigger ledger was not found under workspace/orchestrator/policy-trigger-state")
      fi
    fi
  fi

  if [ "${#issues[@]}" -gt 0 ]; then
    echo "HQ hook health: FAIL" >&2
    if [ "$REQUIRE_LEDGER" -eq 1 ] && [ "$runtime_obs" = "NOT OBSERVED" ]; then
      echo "HQ runtime enforcement: NOT OBSERVED" >&2
      emit_runtime_off_explanation
    fi
    printf '  - %s\n' "${issues[@]+"${issues[@]}"}" >&2
    emit_repair_guidance
    exit 2
  fi

  echo "HQ hook health: PASS"
  echo "  root: $HQ_ROOT"
  echo "  settings: SessionStart and PreToolUse command hooks present"
  echo "  checked via: hq doctor (scoped to hook load + policy-trigger ledger)"
  if [ "$REQUIRE_LEDGER" -eq 1 ]; then
    echo "  ledger: present"
    if [ -n "$SESSION_ID" ]; then
      echo "  session: $SESSION_ID"
    fi
    if [ "$AGENTS_V2_ATTESTED" -eq 1 ]; then
      echo "HQ runtime enforcement: OBSERVED (agents-v2 on-box adapter wrote the policy-trigger ledger)"
    else
      echo "HQ runtime enforcement: OBSERVED (policy-trigger ledger present)"
    fi
  else
    echo "  ledger: not checked (run with --require-ledger after a real Desktop/SDK session)"
  fi
  exit 0
}

# Try the modern path. Returns non-zero (without exiting) to request the inline
# fallback: `hq` missing, `jq` missing, `hq doctor` absent/too old, or its JSON
# not the versioned document this wrapper understands.
try_doctor() {
  command -v hq >/dev/null 2>&1 || return 1
  command -v jq >/dev/null 2>&1 || return 1

  local -a doctor_args=(doctor --json --only "$DOCTOR_FAMILY_SCOPE")
  if [ -n "$SESSION_ID" ]; then
    doctor_args+=(--session-id "$SESSION_ID")
  fi

  # `hq doctor` resolves the tree by walking up from the working directory, so
  # run it with the working directory set to the requested root. A non-zero exit
  # (e.g. an old CLI's "unknown command", or "not inside an HQ tree") must not
  # abort this script under `set -e`, so swallow it and validate the output.
  local json=""
  json="$( cd "$HQ_ROOT" && hq "${doctor_args[@]+"${doctor_args[@]}"}" 2>/dev/null )" || true
  printf '%s' "$json" | jq -e '.schemaVersion and (.results | type == "array")' >/dev/null 2>&1 || return 1

  render_from_doctor "$json"
}

# --- Inline fallback: the original, self-contained implementation -----------
#
# Kept verbatim so this checker still works when `hq` is unavailable — the whole
# reason it exists as a plain shell command. Also the implementation the hq-core
# regression suite (core/scripts/tests/hook-health-check.test.sh) exercises.

# Scan every command hook in one settings file. Claude Code merges
# .claude/settings.local.json over .claude/settings.json, so a hook command that
# lives only in the local overlay fails on a spaced root exactly like a shipped
# one. Appends to ISSUES; takes the file path and the label used in messages.
scan_hook_commands() {
  local file="$1" label="$2" commands unquoted relpath

  # One JSON-encoded command per line: a hook command may contain a newline, so
  # counting raw lines would report one broken command as several.
  commands="$(hook_scan_commands_json "$file")"

  unquoted="$(printf '%s\n' "$commands" | hook_scan_unquoted_commands | grep -c . || true)"
  if [ "$unquoted" -gt 0 ]; then
    if [ "$ROOT_HAS_SPACE" -eq 1 ]; then
      ISSUES+=("${unquoted} hook command(s) in ${label} reference \$CLAUDE_PROJECT_DIR without quotes and this HQ root contains a space, so /bin/sh splits the path and every one of those hooks is failing right now: $HQ_ROOT")
    else
      ISSUES+=("${unquoted} hook command(s) in ${label} reference \$CLAUDE_PROJECT_DIR without quotes; they break on any install path containing a space")
    fi
  fi

  # Only the scripts a command actually runs are required to exist. A guarded
  # optional path (`[ -f "$CLAUDE_PROJECT_DIR/personal/x.sh" ] && …`), a data
  # argument, or a file the hook creates at runtime is absent on a perfectly
  # healthy install, and failing those would make this checker cry wolf.
  while IFS= read -r relpath; do
    [ -n "$relpath" ] || continue
    if [ ! -e "$HQ_ROOT/$relpath" ]; then
      ISSUES+=("a hook command in ${label} runs a script that does not exist: $relpath")
    fi
  done <<EOF
$(printf '%s\n' "$commands" | hook_scan_required_relpaths | sort -u)
EOF
}

run_inline() {
  SETTINGS="$HQ_ROOT/.claude/settings.json"
  LOCAL_SETTINGS="$HQ_ROOT/.claude/settings.local.json"
  LEDGER_DIR="$HQ_ROOT/workspace/orchestrator/policy-trigger-state"
  ISSUES=()
  ISSUES+=("${CLI_FLOOR_ISSUES[@]+"${CLI_FLOOR_ISSUES[@]}"}")
  SCANNED=()
  ROOT_HAS_SPACE=0
  case "$HQ_ROOT" in
    *[[:space:]]*) ROOT_HAS_SPACE=1 ;;
  esac

  # Every hook command is executed by /bin/sh, so an unquoted $CLAUDE_PROJECT_DIR
  # is word-split. On a root whose path contains a space that truncates the
  # script path and every hook dies as a non-blocking error nobody sees.
  #
  # The scan is quote-aware (core/scripts/lib/hook-command-scan.sh): it splits a
  # command the way the shell would and flags only an expansion that really sits
  # outside quotes. "$CLAUDE_PROJECT_DIR/..." and "${CLAUDE_PROJECT_DIR}/..." are
  # split-safe, and so is a quoted token that merely contains the variable such as
  # "--root=$CLAUDE_PROJECT_DIR". This checker diagnoses arbitrary field settings
  # that may have drifted by hand or by merge, and calling a safe form broken
  # would be exactly the confident misdiagnosis it exists to end. The shipped file
  # is separately held to one canonical shape by hook-path-resolution.test.sh.

  if [ ! -f "$SETTINGS" ]; then
    ISSUES+=(".claude/settings.json is missing")
  elif ! command -v jq >/dev/null 2>&1; then
    ISSUES+=("jq is required to inspect .claude/settings.json")
  elif ! jq empty "$SETTINGS" >/dev/null 2>&1; then
    ISSUES+=(".claude/settings.json is not valid JSON")
  else
    scan_hook_commands "$SETTINGS" ".claude/settings.json"
    SCANNED+=(".claude/settings.json")
  fi

  ISSUES+=("${REQUIRED_COMMAND_HOOK_ISSUES[@]+"${REQUIRED_COMMAND_HOOK_ISSUES[@]}"}")
  ISSUES+=("${DIRECT_REGISTRY_HOOK_ISSUES[@]+"${DIRECT_REGISTRY_HOOK_ISSUES[@]}"}")
  ISSUES+=("${LOCAL_HOOK_SHADOW_ISSUES[@]+"${LOCAL_HOOK_SHADOW_ISSUES[@]}"}")
  ISSUES+=("${GUARD_HELPER_ISSUES[@]+"${GUARD_HELPER_ISSUES[@]}"}")
  ISSUES+=("${HOOK_HELPER_ISSUES[@]+"${HOOK_HELPER_ISSUES[@]}"}")

  # The local overlay is optional, so its absence is never an issue — but when it
  # is present Claude Code loads its hooks too, and an unquoted command hiding
  # there produces the same silent failure as one in the shipped file.
  if [ -f "$LOCAL_SETTINGS" ]; then
    if ! command -v jq >/dev/null 2>&1; then
      ISSUES+=("jq is required to inspect .claude/settings.local.json")
    elif ! jq empty "$LOCAL_SETTINGS" >/dev/null 2>&1; then
      ISSUES+=(".claude/settings.local.json is not valid JSON")
    else
      scan_hook_commands "$LOCAL_SETTINGS" ".claude/settings.local.json"
      SCANNED+=(".claude/settings.local.json")
    fi
  fi

  LEDGER_STATE="not checked"
  if [ "$REQUIRE_LEDGER" -eq 1 ]; then
    if [ -n "$SESSION_ID" ]; then
      LEDGER_CANDIDATE="$LEDGER_DIR/$SESSION_ID.txt"
    else
      LEDGER_CANDIDATE=""
    fi
    if { [ -n "$LEDGER_CANDIDATE" ] && [ -f "$LEDGER_CANDIDATE" ]; } || \
       { [ -z "$LEDGER_CANDIDATE" ] && find "$LEDGER_DIR" -type f -name '*.txt' -print -quit 2>/dev/null | grep -q .; }; then
      LEDGER_STATE="present"
    else
      LEDGER_STATE="missing"
      if [ -n "$SESSION_ID" ]; then
        ISSUES+=("policy-trigger ledger was not found for session $SESSION_ID under workspace/orchestrator/policy-trigger-state")
      else
        ISSUES+=("policy-trigger ledger was not found under workspace/orchestrator/policy-trigger-state")
      fi
    fi
  fi

  if [ "${#ISSUES[@]}" -gt 0 ]; then
    echo "HQ hook health: FAIL" >&2
    if [ "$REQUIRE_LEDGER" -eq 1 ] && [ "$LEDGER_STATE" = "missing" ]; then
      echo "HQ runtime enforcement: NOT OBSERVED" >&2
      emit_runtime_off_explanation
    fi
    printf '  - %s\n' "${ISSUES[@]+"${ISSUES[@]}"}" >&2
    emit_repair_guidance
    exit 2
  fi

  echo "HQ hook health: PASS"
  echo "  root: $HQ_ROOT"
  echo "  settings: SessionStart and PreToolUse command hooks present"
  echo "  scanned: $(printf '%s, ' "${SCANNED[@]-none}" | sed 's/, $//')"
  echo "  paths: every \$CLAUDE_PROJECT_DIR expansion is quoted, and every hook script it runs exists"
  if [ "$REQUIRE_LEDGER" -eq 1 ]; then
    echo "  ledger: $LEDGER_STATE"
    if [ -n "$SESSION_ID" ]; then
      echo "  session: $SESSION_ID"
    fi
    echo "HQ runtime enforcement: OBSERVED (policy-trigger ledger present)"
  else
    echo "  ledger: not checked (run with --require-ledger after a real Desktop/SDK session)"
  fi
  exit 0
}

# Prefer `hq doctor`; fall back to the inline checker when it is unavailable.
try_doctor || run_inline
