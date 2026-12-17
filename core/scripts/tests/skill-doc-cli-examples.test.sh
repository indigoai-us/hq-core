#!/usr/bin/env bash
# skill-doc-cli-examples.test.sh — shipped skills must not document CLI usage
# that fails when an agent follows it word for word.
#
# Regressions covered (feedback desk, core-skill-doc-error family):
#   - hq-sync told agents to run `hq sync push <company>`. The positional
#     arguments of `hq sync push` are paths, so the slug was read as a path and
#     the push failed with no company specified. One company is named with
#     `--company <slug>`.
#   - checkpoint step 8 said to "regenerate" workspace/threads/INDEX.md and
#     the company knowledge index without naming a command, so agents guessed
#     commands that do not exist. The step must name
#     `hq core rebuild-index threads` / `company-knowledge --company <slug>`.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail=0

# scan_positional_push <skills-dir> — print every SKILL.md line that passes a
# company placeholder as the positional argument of `hq sync push`.
scan_positional_push() {
  local dir="$1" skill
  for skill in "$dir"/*/SKILL.md; do
    [[ -f "$skill" ]] || continue
    grep -nE 'hq sync push [<{](company|slug|co|company-slug)[>}]' "$skill" \
      | sed "s|^|${skill#"$dir"/}:|" || true
  done
}

# 1. The scanner flags the old wording and accepts the --company form.
mkdir -p "$TMP/skills/bad" "$TMP/skills/good"
printf '%s\n' '- For a single-company sync, use `hq sync push <company>` (already in hq-cli).' \
  > "$TMP/skills/bad/SKILL.md"
printf '%s\n' '- To push one company, run `hq sync push --company <slug> companies/<slug>/<path>`.' \
  '- Or `hq sync push <path> --company {co}`.' > "$TMP/skills/good/SKILL.md"
hits="$(scan_positional_push "$TMP/skills")"
if [[ "$hits" != *"bad/SKILL.md"* ]]; then
  echo "FAIL: scanner missed the positional company example in the fixture" >&2; fail=1
fi
if [[ "$hits" == *"good/SKILL.md"* ]]; then
  echo "FAIL: scanner flagged the --company form in the fixture" >&2; fail=1
fi

# 2. No shipped skill documents the positional company form.
hits="$(scan_positional_push "$ROOT/.claude/skills")"
if [[ -n "$hits" ]]; then
  echo "FAIL: shipped skills pass a company as the positional path of hq sync push:" >&2
  echo "$hits" >&2; fail=1
fi

# 3. hq-sync names the single-company form with --company.
if ! grep -qF 'hq sync push --company <slug>' "$ROOT/.claude/skills/hq-sync/SKILL.md"; then
  echo "FAIL: hq-sync skill does not show the --company form for a single-company push" >&2; fail=1
fi

# 4. checkpoint names the real index rebuild commands, and allows them.
checkpoint="$ROOT/.claude/skills/checkpoint/SKILL.md"
for cmd in 'hq core rebuild-index threads' 'hq core rebuild-index company-knowledge --company <slug>' 'Bash(hq core rebuild-index:*)'; do
  if ! grep -qF "$cmd" "$checkpoint"; then
    echo "FAIL: checkpoint skill does not contain: $cmd" >&2; fail=1
  fi
done

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi
echo "skill-doc-cli-examples: PASS"
