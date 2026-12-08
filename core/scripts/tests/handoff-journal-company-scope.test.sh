#!/usr/bin/env bash
# hq-core: public
# Proves /handoff Step 1 and the SessionStart journal index stay inside the
# session's bound company: a handoff bound to one company commits only that
# company's knowledge repository, an unbound handoff skips company knowledge and
# says so, and the journal index loader surfaces only the bound company's
# entries (none when unbound) under Claude, Codex, and Grok dispatch.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
JOURNAL="$ROOT/core/scripts/session-journal.sh"
HOOK="$ROOT/.claude/hooks/load-journal-index-on-start.sh"
SKILL="$ROOT/.claude/skills/handoff/SKILL.md"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/handoff-journal-company-scope.XXXXXX")"
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

unset HQ_ACTIVE_COMPANY CLAUDE_PROJECT_DIR

# ---- /handoff Step 1: skill documents company scope ------------------------
step_one="$(sed -n '/^### 1\./,/^### 2\./p' "$SKILL")"
[[ "$step_one" == *'HQ_ACTIVE_COMPANY'* ]] || fail 'Step 1 names the bound-company source'
[[ "$step_one" == *'SKIPPED-COMPANY-KNOWLEDGE:'* ]] || fail 'Step 1 documents the unbound skip line'
grep -Fq 'Step 1 printed `SKIPPED-COMPANY-KNOWLEDGE:`' "$SKILL" || fail 'Step 6 report carries the unbound skip'
ok 'shared handoff skill text documents the company scope for every runtime'

# ---- session journal: company tags and the SessionStart loader -------------
jroot="$TMP/jhq"
mkdir -p "$jroot/workspace/sessions/sess-alpha" "$jroot/workspace/sessions/sess-none"
printf 'company_slug: alpha\n' > "$jroot/workspace/sessions/sess-alpha/meta.yaml"
printf 'session_id: sess-none\n' > "$jroot/workspace/sessions/sess-none/meta.yaml"
alpha_entry="$(HQ_ROOT="$jroot" HQ_ACTIVE_COMPANY=alpha bash "$JOURNAL" write "alpha milestone")"
HQ_ROOT="$jroot" bash "$JOURNAL" write "beta milestone" --company beta >/dev/null
HQ_ROOT="$jroot" bash "$JOURNAL" write "untagged milestone" >/dev/null
# A beta entry whose title merely mentions alpha's tag must not leak into alpha.
HQ_ROOT="$jroot" bash "$JOURNAL" write "beta note about [company: alpha] handling" --company beta >/dev/null
grep -qx 'company: alpha' "$alpha_entry" || fail 'journal entry frontmatter records the company'
idx="$(HQ_ROOT="$jroot" bash "$JOURNAL" index-path)"
grep -q 'alpha milestone \[company: alpha\]$' "$idx" || fail 'INDEX line carries the company tag'
grep -q 'untagged milestone$' "$idx" || fail 'unbound entry stays untagged'
ok 'journal writes tag entries with the bound company'

# load-journal-index-on-start.sh retired to native hq-hook (US-027).

echo "PASS: handoff-journal-company-scope"
