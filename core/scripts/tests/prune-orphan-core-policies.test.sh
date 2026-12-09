#!/usr/bin/env bash
# hq-core: public
# Tests core/scripts/prune-orphan-core-policies.sh and verifies the repo's
# core/settings/shipped-core-policies.txt manifest matches core/policies/*.md.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRIPT="$ROOT/core/scripts/prune-orphan-core-policies.sh"

fail=0
pass() { echo "ok - $1"; }
err() { echo "FAIL - $1" >&2; fail=1; }

# 1. Shipped manifest matches repo core/policies/*.md
if bash "$SCRIPT" "$ROOT" --check-manifest >/dev/null; then
  pass "repo manifest matches core/policies/*.md"
else
  err "repo manifest matches core/policies/*.md"
fi

# 2. Isolated fixture tests
tmp="$(mktemp -d "${TMPDIR:-/tmp}/prune-orphan-core-policies-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

hq="$tmp/hq"
outside="$tmp/outside"
backup="$tmp/backup"
mkdir -p "$hq/core/policies" "$hq/core/settings" "$hq/personal/policies" "$outside"

cat > "$hq/core/policies/shipped-a.md" <<'EOF'
---
id: shipped-a
---
EOF
cat > "$hq/core/policies/shipped-b.md" <<'EOF'
---
id: shipped-b
---
EOF
cat > "$hq/core/policies/orphan-old.md" <<'EOF'
---
id: orphan-old
---
EOF
cat > "$hq/core/policies/_digest.md" <<'EOF'
# digest
EOF
cat > "$hq/personal/policies/personal-rule.md" <<'EOF'
---
id: personal-rule
---
EOF
ln -s "$hq/personal/policies/personal-rule.md" "$hq/core/policies/personal-rule.md"

cat > "$hq/core/settings/shipped-core-policies.txt" <<'EOF'
# Shipped list
shipped-a.md
shipped-b.md
EOF

# 2a. --check finds orphan-old.md and exits 1 without moving anything
out="$(bash "$SCRIPT" "$hq" --check 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s\n' "$out" | grep -qF "would move: core/policies/orphan-old.md" \
   && [ -f "$hq/core/policies/orphan-old.md" ]; then
  pass "--check reports orphan and leaves disk untouched"
else
  err "--check reports orphan and leaves disk untouched (rc=$rc out=$out)"
fi

# 2b. Apply moves ONLY orphan-old.md to backup, keeps shipped, symlink, _digest.md
out="$(bash "$SCRIPT" "$hq" --backup-dir "$backup" 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] \
   && [ ! -e "$hq/core/policies/orphan-old.md" ] \
   && [ -f "$backup/core/policies/orphan-old.md" ] \
   && [ -f "$hq/core/policies/shipped-a.md" ] \
   && [ -f "$hq/core/policies/shipped-b.md" ] \
   && [ -f "$hq/core/policies/_digest.md" ] \
   && [ -L "$hq/core/policies/personal-rule.md" ] \
   && [ -f "$hq/personal/policies/personal-rule.md" ]; then
  pass "apply moves only orphan regular files to backup and preserves shipped/symlinks/_digest"
else
  err "apply moves only orphan regular files to backup (rc=$rc out=$out)"
fi

# 2c. Second --check is now clean (exit 0)
if bash "$SCRIPT" "$hq" --check >/dev/null 2>&1; then
  pass "second --check exits 0 when clean"
else
  err "second --check exits 0 when clean"
fi

# 2d. Empty manifest refuses (exit 2) and touches nothing
: > "$hq/core/settings/shipped-core-policies.txt"
bash "$SCRIPT" "$hq" --backup-dir "$backup" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 2 ] && [ -f "$hq/core/policies/shipped-a.md" ]; then
  pass "empty manifest fails closed with exit 2"
else
  err "empty manifest fails closed with exit 2 (rc=$rc)"
fi

# 2e. core/policies symlinked outside hq-root refuses (exit 2)
hq2="$tmp/hq2"
mkdir -p "$hq2/core/settings"
ln -s "$outside" "$hq2/core/policies"
printf 'shipped-a.md\n' > "$hq2/core/settings/shipped-core-policies.txt"
bash "$SCRIPT" "$hq2" --check >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 2 ]; then
  pass "symlinked core/policies outside hq-root fails closed with exit 2"
else
  err "symlinked core/policies outside hq-root fails closed with exit 2 (rc=$rc)"
fi

[ "$fail" -eq 0 ] || exit 1
echo "ALL PASS: prune-orphan-core-policies"
