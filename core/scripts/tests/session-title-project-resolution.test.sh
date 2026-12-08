#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "${BASH_SOURCE[0]%/*}/../../.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/session-title-project-resolution.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
pass() { printf 'PASS: %s\n' "$1"; }

HQ="$TMP/hq"
HOME_FIXTURE="$TMP/home"
mkdir -p "$HQ/.claude/hooks" "$HQ/.claude/state" "$HQ/core/scripts" \
  "$HQ/companies/alpha" "$HOME_FIXTURE/.hq/work-context/sessions"
cp "$ROOT/.claude/hooks/auto-session-project.sh" "$HQ/.claude/hooks/auto-session-project.sh"
cp "$ROOT/core/scripts/hook-lib.sh" "$HQ/core/scripts/hook-lib.sh"
cp "$ROOT/core/scripts/session-title.sh" "$HQ/core/scripts/session-title.sh"
cp "$ROOT/core/scripts/session-title-config.sh" "$HQ/core/scripts/session-title-config.sh"
chmod +x "$HQ/core/scripts/session-title.sh"
printf 'companies:\n  alpha:\n  beta:\n' > "$HQ/companies/manifest.yaml"

run_project_hook() {
  local sid="$1" payload
  payload="$(printf '{"hook_event_name":"UserPromptSubmit","prompt":"hello","session_id":"%s"}' "$sid")"
  printf '%s' "$payload" | env HQ_ROOT="$HQ" CLAUDE_PROJECT_DIR="$HQ" \
    HOME="$HOME_FIXTURE" WORK_MESH_HOME="$HOME_FIXTURE" \
    bash "$HQ/.claude/hooks/auto-session-project.sh" >/dev/null
}

NO_PROJECT_SID=no-project
run_project_hook "$NO_PROJECT_SID"
NO_PROJECT_MARKER="$HQ/.claude/state/auto-session-project-$NO_PROJECT_SID"
[ -f "$NO_PROJECT_MARKER" ] || fail 'no-project resolution did not publish its completion marker'
[ ! -s "$NO_PROJECT_MARKER" ] || fail 'no-project completion marker must stay empty'
pass 'no-project resolution publishes an empty completion marker'

BOUND_SID=bound-project
mkdir -p "$HOME_FIXTURE/.hq/work-context/sessions"
printf '%s\n' '{"contextStatus":"bound","companySlug":"alpha","projectId":"demo","companyUid":"cmp_test"}' \
  > "$HOME_FIXTURE/.hq/work-context/sessions/$BOUND_SID.json"
run_project_hook "$BOUND_SID"
BOUND_MARKER="$HQ/.claude/state/auto-session-project-$BOUND_SID"
EXPECTED_PROJECT="$HQ/companies/alpha/projects/demo"
[ "$(cat "$BOUND_MARKER")" = "$EXPECTED_PROJECT" ] || fail 'bound project path was not preserved in the completion marker'
pass 'bound project resolution publishes the project path'

# A same-named project in another company must not supply this session's
# status glyph. Company and project identity come from the session pointer.
mkdir -p "$HQ/companies/alpha/projects/demo" "$HQ/companies/beta/projects/demo" \
  "$HQ/workspace/orchestrator"
printf '%s\n' "$HQ/companies/alpha/projects/demo" \
  > "$HQ/.claude/state/auto-session-project-company-collision"
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
cat > "$HQ/workspace/orchestrator/state.json" <<JSON
{"projects":[{"name":"demo","prdPath":"companies/beta/projects/demo/prd.json","state":"COMPLETED","updatedAt":"$now"}]}
JSON
collision_title="$(HQ_ROOT="$HQ" bash "$HQ/core/scripts/session-title.sh" \
  --session-id company-collision --command chat)"
case "$collision_title" in *'✅'*) fail 'same-named project from another company supplied the completion glyph' ;; esac
case "$collision_title" in *demo*) ;; *) fail "session project title missing: $collision_title" ;; esac
pass 'same-named project in another company does not supply the status glyph'
