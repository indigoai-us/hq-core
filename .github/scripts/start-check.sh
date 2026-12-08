#!/usr/bin/env bash
#
# start-check.sh — does this commit of the HQ scaffold install and start?
#
# 1. Copies the committed tree (git archive HEAD) into a throwaway HQ folder
#    under a throwaway HOME. The runner's own HOME and HQ are never touched.
# 2. Installs the hq CLI (HQ_CLI_SPEC, default the public npm release) into a
#    throwaway npm prefix. When HQ_CLI_TEAM_FILE names a team build (see
#    start-check-team-version.sh), installs that exact build from the public
#    releases path, verified against its signed release manifest, and uses it
#    instead. Then runs `hq reindex` on the folder, which installs the hook
#    engine and registers the hooks.
# 3. Starts a session the way Claude Code does: runs every SessionStart hook
#    registered in .claude/settings.json, then every PreToolUse hook with one
#    ordinary Read call. The Read must be allowed: exit 0 and no deny or ask
#    decision. Hooks are run and read, never changed.
#
# Writes "pass" to RESULT_FILE only when every step succeeded; anything else
# (an error, a blocked call, a cancel) leaves no pass and the caller reports
# failure. No step waits on the clock: each hook command carries its own
# bounded timeout, as it does in a real session.
#
# Env: RESULT_FILE (required), HQ_CLI_SPEC (optional npm spec),
# HQ_CLI_TEAM_FILE (optional team version JSON), TESTED_FILE (optional: gets
# "team <ver>" or "stable <ver> ..." on a pass, naming the CLI tested).
set -euo pipefail

: "${RESULT_FILE:?RESULT_FILE is required}"
rm -f "$RESULT_FILE"
cli_spec="${HQ_CLI_SPEC:-@indigoai-us/hq-cli@latest}"

repo="$(git rev-parse --show-toplevel)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/hq-start-check.XXXXXX")"
cleanup() { rm -rf "$scratch"; }
trap cleanup EXIT

hq_root="$scratch/hq"
mkdir -p "$hq_root" "$scratch/home" "$scratch/npm"
export HOME="$scratch/home"
export npm_config_cache="$scratch/npm-cache"
export HQ_TELEMETRY=0
export PATH="$scratch/npm/bin:$PATH"

echo "::group::Copy the scaffold into a throwaway HQ folder"
git -C "$repo" archive HEAD | tar -x -C "$hq_root"
test -f "$hq_root/.claude/settings.json"
echo "commit $(git -C "$repo" rev-parse HEAD) -> $hq_root"
echo "::endgroup::"

echo "::group::Install the hq CLI ($cli_spec)"
npm install --global --prefix "$scratch/npm" "$cli_spec" --no-audit --no-fund --loglevel=error
command -v hq
stable_version="$(hq --version)"
echo "$stable_version"
echo "::endgroup::"

# The team build named in HQ_CLI_TEAM_FILE, verified with the stable CLI's own
# release-manifest code and trusted keys, then put first on PATH. Without a
# readable team version the check runs on the stable CLI and TESTED_FILE says
# so; a team version that fails verification or install fails the check.
tested="stable $stable_version"
team_file="${HQ_CLI_TEAM_FILE:-}"
if [ -n "$team_file" ] && [ -s "$team_file" ]; then
  team_version="$(jq -r '.version' "$team_file")"
  echo "::group::Install the hq CLI team build $team_version"
  stable_root="$(npm root --global --prefix "$scratch/npm")/@indigoai-us/hq-cli"
  team_root="$(node "$repo/.github/scripts/install-team-cli.mjs" \
    --stable-cli "$stable_root" \
    --version "$team_version" \
    --git-sha "$(jq -r '.git_sha' "$team_file")" \
    --manifest-sha256 "$(jq -r '.manifest_sha256' "$team_file")" \
    --dest "$scratch/team-cli")"
  mkdir -p "$scratch/team-bin"
  printf '#!/bin/sh\nexec node "%s/dist/index.js" "$@"\n' "$team_root" > "$scratch/team-bin/hq"
  chmod 755 "$scratch/team-bin/hq"
  export PATH="$scratch/team-bin:$PATH"
  running="$(hq --version)"
  if [ "$running" != "$team_version" ]; then
    echo "hq on PATH is $running, not the team build $team_version" >&2
    exit 1
  fi
  echo "hq $running"
  tested="team $team_version"
  echo "::endgroup::"
else
  reason="$(cat "${team_file}.reason" 2>/dev/null || true)"
  echo "No team build to check (${reason:-no team version given}); checking the stable CLI $stable_version."
  tested="stable $stable_version (team version unavailable)"
fi

echo "::group::hq reindex"
(cd "$hq_root" && hq reindex --repo-root "$hq_root" --lock-timeout 0)
echo "::endgroup::"

# run_hooks EVENT PAYLOAD — runs every command registered for EVENT with
# PAYLOAD on stdin, as Claude Code does. Prints each command's stdout to
# $scratch/out-EVENT-N.json and fails on a non-zero exit.
run_hooks() {
  local event="$1" payload="$2" n=0 cmd status
  local cmds_file="$scratch/cmds-$event"
  jq -r --arg e "$event" '.hooks[$e] // [] | .[].hooks[]? | select(.type == "command") | .command | @base64' \
    "$hq_root/.claude/settings.json" > "$cmds_file"
  if [ ! -s "$cmds_file" ]; then
    echo "no $event hooks registered" >&2
    return 1
  fi
  while IFS= read -r encoded; do
    n=$((n + 1))
    cmd="$(printf '%s' "$encoded" | base64 --decode)"
    set +e
    printf '%s' "$payload" | (cd "$hq_root" && CLAUDE_PROJECT_DIR="$hq_root" sh -c "$cmd") \
      > "$scratch/out-$event-$n.json" 2> "$scratch/err-$event-$n.txt"
    status=$?
    set -e
    if [ "$status" -ne 0 ]; then
      echo "$event hook $n exited $status" >&2
      tail -n 20 "$scratch/err-$event-$n.txt" >&2 || true
      return 1
    fi
    echo "$event hook $n: exit 0"
  done < "$cmds_file"
}

session_id="start-check-$(date +%s)"
transcript="$scratch/transcript.jsonl"
: > "$transcript"

echo "::group::SessionStart hooks"
run_hooks SessionStart "$(jq -cn --arg s "$session_id" --arg c "$hq_root" --arg t "$transcript" \
  '{session_id: $s, transcript_path: $t, cwd: $c, hook_event_name: "SessionStart", source: "startup"}')"
echo "::endgroup::"

echo "::group::First tool call: Read README.md"
run_hooks PreToolUse "$(jq -cn --arg s "$session_id" --arg c "$hq_root" --arg t "$transcript" --arg f "$hq_root/README.md" \
  '{session_id: $s, transcript_path: $t, cwd: $c, permission_mode: "default", hook_event_name: "PreToolUse",
    tool_name: "Read", tool_input: {file_path: $f}}')"
for out in "$scratch"/out-PreToolUse-*.json; do
  [ -s "$out" ] || continue
  decision="$(jq -r '(.hookSpecificOutput.permissionDecision // .decision // "") | ascii_downcase' "$out" 2>/dev/null || true)"
  case "$decision" in
    deny|ask|block)
      echo "the first Read was not allowed (decision: $decision)" >&2
      jq -r '.hookSpecificOutput.permissionDecisionReason // .reason // empty' "$out" >&2 || true
      exit 1 ;;
  esac
done
echo "the first Read was allowed"
echo "::endgroup::"

if [ -n "${TESTED_FILE:-}" ]; then printf '%s' "$tested" > "$TESTED_FILE"; fi
printf 'pass' > "$RESULT_FILE"
