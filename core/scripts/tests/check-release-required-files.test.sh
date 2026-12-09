#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
SCRIPT="$ROOT/core/scripts/check-release-required-files.sh"
WF="$ROOT/.github/workflows/promote-to-hq-core.yml"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$*"; }

[ -x "$SCRIPT" ] || fail "check-release-required-files.sh is missing or not executable"

tree() {
  local dir="$TMP/$1"
  mkdir -p "$dir/.claude/hooks"
  printf '%s\n' "$dir"
}
expect() {
  local want="$1" dir="$2" label="$3" rc=0
  bash "$SCRIPT" "$dir" > "$TMP/out" 2>&1 || rc=$?
  [ "$rc" = "$want" ] || fail "$label: exit $rc, wanted $want: $(cat "$TMP/out")"
  ok "$label"
}

good="$(tree good)"
printf '#!/usr/bin/env bash\nexit 0\n' > "$good/.claude/hooks/hook-gate.sh"
chmod +x "$good/.claude/hooks/hook-gate.sh"
expect 0 "$good" "a tree with an executable hook-gate.sh passes"

missing="$(tree missing)"
expect 1 "$missing" "a tree without hook-gate.sh fails"
grep -q 'hook-gate.sh: is missing' "$TMP/out" || fail "the missing-file message does not name hook-gate.sh"
ok "the failure names the missing file"

empty="$(tree empty)"
: > "$empty/.claude/hooks/hook-gate.sh"
chmod +x "$empty/.claude/hooks/hook-gate.sh"
expect 1 "$empty" "an empty hook-gate.sh fails"

noexec="$(tree noexec)"
printf '#!/usr/bin/env bash\n' > "$noexec/.claude/hooks/hook-gate.sh"
chmod 644 "$noexec/.claude/hooks/hook-gate.sh"
expect 1 "$noexec" "a hook-gate.sh without the executable bit fails"

noshebang="$(tree noshebang)"
printf 'exit 0\n' > "$noshebang/.claude/hooks/hook-gate.sh"
chmod +x "$noshebang/.claude/hooks/hook-gate.sh"
expect 1 "$noshebang" "a hook-gate.sh without a shebang fails"

linked="$(tree linked)"
ln -s "$good/.claude/hooks/hook-gate.sh" "$linked/.claude/hooks/hook-gate.sh"
expect 1 "$linked" "a symlinked hook-gate.sh fails"

expect 2 "$TMP/does-not-exist" "a tree that is not a directory fails with exit 2"

expect 0 "$ROOT" "this repository ships hook-gate.sh"

sync_line="$(grep -n 'staging/ target/' "$WF" | head -1 | cut -d: -f1)"
check_line="$(grep -n 'check-release-required-files.sh target' "$WF" | head -1 | cut -d: -f1)"
commit_line="$(grep -n -- '- name: Commit$' "$WF" | head -1 | cut -d: -f1)"
[ -n "$sync_line" ] && [ -n "$check_line" ] && [ -n "$commit_line" ] \
  || fail "the promote workflow does not run the required-files check"
[ "$check_line" -gt "$sync_line" ] && [ "$check_line" -lt "$commit_line" ] \
  || fail "the promote workflow must run the check after the tree sync and before the commit"
ok "the promote workflow runs the check on the release tree before committing"

printf '%s checks passed\n' "$pass"
