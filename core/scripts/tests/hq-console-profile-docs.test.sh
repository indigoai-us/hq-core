#!/usr/bin/env bash
# hq-core: public
# Console docs must not send people to /personal/profile to add secondary emails.
# That page is account deletion only (console.account-delete); a visit with the
# flag off goes to the landing page (feedback_ede84a02).
set -euo pipefail

HQ_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
DOC="$HQ_SRC/core/knowledge/public/hq-core/hq-console.md"

fail() { echo "FAIL: $*" >&2; exit 1; }
[ -f "$DOC" ] || fail "missing $DOC"

row=$(grep '| `/personal/profile`' "$DOC" || true)
[ -n "$row" ] || fail "hq-console.md has no /personal/profile row"

grep -q 'Account deletion only' <<<"$row" || fail "profile row must say account deletion only"
grep -q 'console.account-delete' <<<"$row" || fail "profile row must name console.account-delete"
grep -q 'Secondary emails are not edited here' <<<"$row" || fail "profile row must say secondary emails are not edited here"
grep -q 'Name, avatar, secondary emails' <<<"$row" && fail "profile row still lists name/avatar/secondary emails as the task"

echo "  ok hq-console profile row"
