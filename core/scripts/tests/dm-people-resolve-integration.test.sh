#!/usr/bin/env bash
# Regression: the /dm skill must CONFIRM a recipient before sending, resolving
# names and team aliases through the built-in `hq who` resolver
# (feature-dm-skill-email-confirm; replaced `hq people resolve` in the
# dm-uses-hq-who change) instead of sending to an unconfirmed recipient or
# searching files for an email. `hq dm`'s `allowed-tools` is `Bash(hq:*)`, so
# the skill calls `hq who` directly. This is an instruction skill, so the
# contract is structural: the SKILL.md must wire the resolve path and handle
# every outcome.
#
# Guards:
#   1. Name resolution goes through `hq who` (with a --json form), and the
#      skill forbids searching files to guess a recipient.
#   2. All three resolver outcomes are handled (`->` match / `ambiguous, pick
#      one` / `no match`) and each non-match case STOPS rather than sending a
#      guess.
#   3. Resolution is single-company and tenancy-safe (scoped via --company /
#      the session company), never fanned across every company.
#   4. The email / personUid fast path is preserved (passed through verbatim,
#      no lookup).
#   5. Negative: the retired `hq people resolve` / `hq people search` path and
#      the old cross-company glob-everything resolution are gone.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SKILL="$ROOT/.claude/skills/dm/SKILL.md"

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -f "$SKILL" ] || fail "missing dm skill: $SKILL"

# 1. hq who wired in; no file searching
grep -q 'hq who ' "$SKILL" \
  || fail "dm skill must resolve names via 'hq who'"
grep -q 'hq who .*--json' "$SKILL" \
  || fail "dm skill must document the machine-readable 'hq who ... --json' form"
grep -q 'never search' "$SKILL" \
  || fail "dm skill must forbid searching files to guess a recipient"
grep -q 'dm-directory.yaml' "$SKILL" \
  || fail "dm skill must name dm-directory.yaml as the team-alias source"

# 2. Every resolver outcome is handled
grep -q 'Name  ->  <recipient>' "$SKILL" \
  || fail "dm skill must handle the 'Name -> <recipient>' match line"
grep -q 'ambiguous, pick one' "$SKILL" \
  || fail "dm skill must handle the 'ambiguous, pick one' outcome"
grep -q 'no match' "$SKILL" \
  || fail "dm skill must handle the 'no match' outcome"
grep -q 'ambiguous, pick one.*STOP' "$SKILL" \
  || fail "dm skill must STOP on an ambiguous match"
grep -q 'no match.*STOP' "$SKILL" \
  || fail "dm skill must STOP on no match"
grep -qi 'do not send a guess' "$SKILL" \
  || fail "dm skill must state it never sends to an unconfirmed recipient"

# 3. Single-company + tenancy-safe scoping
grep -qi 'single-company' "$SKILL" \
  || fail "dm skill must state resolution is single-company"
grep -qi 'tenancy' "$SKILL" \
  || fail "dm skill must call out tenancy-safety"
grep -q 'hq who .*--company' "$SKILL" \
  || fail "dm skill must document 'hq who ... --company' scoping"

# 4. Fast path preserved
grep -qi 'fast path' "$SKILL" \
  || fail "dm skill must preserve the email/personUid fast path"
grep -q 'verbatim' "$SKILL" \
  || fail "dm skill must pass a resolved recipient through verbatim"
grep -q 'needs no lookup' "$SKILL" \
  || fail "dm skill must say an email / prs_ / agt_ token needs no lookup"

# 5. Negatives: retired resolver and cross-company glob resolution are gone
if grep -q 'hq people resolve\|hq people search' "$SKILL"; then
  fail "dm skill still references the retired 'hq people resolve/search' path (use hq who)"
fi
if tr '\n' ' ' < "$SKILL" | grep -q 'hq people[[:space:]]*resolve'; then
  fail "dm skill still references 'hq people resolve' across a line wrap (use hq who)"
fi
if grep -q 'covers \*\*all\*\* the companies' "$SKILL"; then
  fail "dm skill still instructs cross-company glob resolution (should be single-company via hq who)"
fi

echo "dm-people-resolve-integration: ok (confirm-before-send via hq who; single-company, tenancy-safe; all outcomes handled)"
