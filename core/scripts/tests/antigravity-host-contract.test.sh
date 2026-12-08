#!/usr/bin/env bash
# Google Antigravity host contract: the shipped files Antigravity reads, the
# release manifest that ships them, and the HQ scripts that recognize the host.
# Antigravity facts: https://antigravity.google/docs/rules (workspace rules in
# .agents/rules/*.md need `trigger:` frontmatter; files are cut at 24,000
# bytes; AGENTS.md at the workspace root is read natively) and
# https://antigravity.google/docs/skills (.agents/skills/<name>/SKILL.md).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
limit=24000

# 1. The always-on workspace rule.
rule="$ROOT/.agents/rules/hq.md"
[ -f "$rule" ] || fail ".agents/rules/hq.md is missing"
[ "$(sed -n 1p "$rule")" = '---' ] || fail "rule must open with YAML frontmatter"
awk 'NR==1{next} /^---$/{exit} {print}' "$rule" > "$TMP/frontmatter"
grep -qx 'trigger: always_on' "$TMP/frontmatter" \
  || fail "rule frontmatter must set trigger: always_on (Antigravity drops rules without a valid trigger)"
grep -q '\.claude/CLAUDE\.md' "$rule" || fail "rule must point at the charter"
grep -q '\.claude/personal-context\.md' "$rule" \
  || fail "rule must name personal-context.md, which Antigravity cannot @import"
grep -q 'personal/CLAUDE\.md' "$rule" || fail "rule must name the personal overlay"
grep -q 'hq-hook' "$rule" || fail "rule must document native Rust hq-hook wiring"
if grep -q 'do not run in Antigravity yet' "$rule"; then
  fail "rule still carries stale 'do not run in Antigravity yet' notice"
fi
[ ! -f "$ROOT/.agents/hooks.json" ] \
  || fail "workspace .agents/hooks.json must not be shipped (double-fires with ~/.gemini/config/hooks.json)"
[ "$(wc -c < "$rule")" -lt "$limit" ] || fail "rule exceeds Antigravity's per-file limit"

# 2. The charter Antigravity reads through AGENTS.md, inside the size limit.
[ -L "$ROOT/AGENTS.md" ] || fail "AGENTS.md must stay a symlink to the charter"
[ "$(readlink "$ROOT/AGENTS.md")" = '.claude/CLAUDE.md' ] || fail "AGENTS.md must point at .claude/CLAUDE.md"
[ "$(wc -c < "$ROOT/.claude/CLAUDE.md")" -lt "$limit" ] \
  || fail "charter exceeds Antigravity's ${limit}-byte per-file limit and would be truncated"
grep -q 'Google Antigravity' "$ROOT/.claude/CLAUDE.md" || fail "charter host line must name Google Antigravity"
grep -q 'Codex `/` menu holds only Codex built-ins' "$ROOT/.claude/CLAUDE.md" \
  || fail "charter must tell Codex users that HQ commands open with \$ (the Codex / menu lists only built-ins)"
grep -q '`$deploy`' "$ROOT/.claude/CLAUDE.md" || fail "charter must give the Codex \$deploy example"

# 3. Skills reach Antigravity through .agents/skills (either legacy symlink
#    to ../.claude/skills or generated per-skill symlink directory).
if [ -L "$ROOT/.agents/skills" ]; then
  [ "$(readlink "$ROOT/.agents/skills")" = '../.claude/skills' ] \
    || fail ".agents/skills legacy symlink must point at ../.claude/skills"
elif [ -d "$ROOT/.agents/skills" ]; then
  skill_links=0
  for link in "$ROOT/.agents/skills"/*; do
    [ -L "$link" ] || continue
    target="$(readlink "$link")"
    case "$target" in
      ../../.claude/skills/*) ;;
      *) fail ".agents/skills/$(basename "$link") must point at ../../.claude/skills/* (got: $target)" ;;
    esac
    [ -f "$link/SKILL.md" ] || fail ".agents/skills/$(basename "$link") does not resolve to a readable SKILL.md"
    skill_links=$((skill_links + 1))
  done
  [ "$skill_links" -gt 0 ] || fail ".agents/skills directory contains no per-skill symlinks"
else
  fail ".agents/skills must be a symlink to ../.claude/skills or a generated per-skill symlink directory"
fi

# 4. The release manifest ships and locks .agents/ and .grok/ consistently.
awk '/^rules:/{r=1} r&&/^  locked:/{l=1;next} l&&/^  [a-z]/{exit} l{print}' "$ROOT/core/core.yaml" > "$TMP/locked"
grep -qx '    - \.agents/' "$TMP/locked" || fail "core.yaml rules.locked must include .agents/"
grep -qx '    - \.grok/' "$TMP/locked" || fail "core.yaml rules.locked must include .grok/"
awk '/^replace_from_staging:/{r=1} r&&/^  paths:/{p=1;next} p&&/^  [a-z]/{exit} p{print}' "$ROOT/core/core.yaml" > "$TMP/replaced"
grep -qx '    - \.agents' "$TMP/replaced" || fail "core.yaml replace_from_staging.paths must include .agents"
grep -qx '    - \.grok' "$TMP/replaced" || fail "core.yaml replace_from_staging.paths must include .grok"

# 5. hq-session.sh resolves ANTIGRAVITY_CONVERSATION_ID directly, and prints the
#    manual fallback remedy only when it is unset or invalid inside Antigravity.
mkdir -p "$TMP/hq/workspace/sessions" "$TMP/hq/companies/acme"
run_hs() {
  env -u HQ_SESSION_ID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_SESSION_ID \
    -u CODEX_SESSION_ID -u CODEX_THREAD_ID -u GROK_SESSION_ID \
    -u ANTIGRAVITY_CONVERSATION_ID -u HQ_FLEET_SESSION_ID \
    -u CURSOR_AGENT -u CURSOR_TRACE_ID -u __CFBundleIdentifier \
    HQ_ROOT="$TMP/hq" CLAUDE_PROJECT_DIR="$TMP/hq" HQ_HQ_SESSION_NO_CLI=1 "$@" \
    bash "$ROOT/core/scripts/hq-session.sh" set senior user >/dev/null 2>"$TMP/err"
}
if run_hs __CFBundleIdentifier=com.google.antigravity; then fail "write without identity was permitted"; fi
grep -q 'ANTIGRAVITY_CONVERSATION_ID is unset or invalid in this Google Antigravity shell' "$TMP/err" \
  || fail "Antigravity shell got no session-id remedy: $(cat "$TMP/err")"
grep -q 'HQ_SESSION_ID' "$TMP/err" || fail "Antigravity remedy must name HQ_SESSION_ID"
if run_hs __CFBundleIdentifier=com.example.other; then fail "write without identity was permitted"; fi
if grep -q 'Antigravity' "$TMP/err"; then fail "Antigravity remedy printed outside Antigravity"; fi
run_hs __CFBundleIdentifier=com.google.antigravity ANTIGRAVITY_CONVERSATION_ID=ag-conv-1 \
  || fail "Antigravity write with ANTIGRAVITY_CONVERSATION_ID failed: $(cat "$TMP/err")"
[ -f "$TMP/hq/workspace/sessions/ag-conv-1/meta.yaml" ] \
  || fail "Antigravity session record not keyed by ANTIGRAVITY_CONVERSATION_ID"
if grep -q 'is unset or invalid' "$TMP/err"; then
  fail "Antigravity remedy printed when ANTIGRAVITY_CONVERSATION_ID was valid"
fi

# 6. setup-status counts Antigravity conversation history as prior AI footprint.
mkdir -p "$TMP/bin" "$TMP/root/companies" "$TMP/home/.gemini/antigravity/conversations"
printf 'companies: {}\n' > "$TMP/root/companies/manifest.yaml"
: > "$TMP/home/.gemini/antigravity/conversations/c1.pb"
printf '#!/bin/sh\nshift\nexec "$@"\n' > "$TMP/bin/timeout"
cat > "$TMP/bin/hq" <<'STUB'
#!/bin/sh
echo '{"authenticated":false}'
STUB
chmod +x "$TMP/bin/timeout" "$TMP/bin/hq"
context_import() {
  PATH="$TMP/bin:$PATH" HOME="$1" bash "$ROOT/core/scripts/setup-status.sh" --root "$TMP/root" --json 2>/dev/null \
    | jq -r '.checks[] | select(.id == "context-import") | .detail' || true
}
[ "$(context_import "$TMP/home")" = 'prior AI footprint found; run /import-context to adopt it' ] \
  || fail "Antigravity conversations were not counted as prior footprint"
mkdir -p "$TMP/empty-home"
[ "$(context_import "$TMP/empty-home")" = 'no prior AI footprint found' ] \
  || fail "empty HOME reported a prior footprint"

echo "PASS: Antigravity rule, charter size, skills link, release manifest, session-id remedy and history scan"
