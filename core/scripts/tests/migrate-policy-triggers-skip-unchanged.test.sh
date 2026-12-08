#!/usr/bin/env bash
# core/scripts/migrate-policy-triggers.sh, the generated forwarder, forwards an
# argument form to hq. (hq-hook-perf HP-7)
#
# The SessionStart wrapper migrate-policy-triggers-if-changed.sh, whose
# skip-when-unchanged rules this file used to test, was retired to the native
# hq-hook port in US-062 (hq-cli session_start_ss1/migrate_triggers.rs). Its
# cases went with it; this file keeps the case that ran the kept forwarder.
set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$TEST_DIR/../../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# A fake hq that records every `core ... migrate-policy-triggers` call and
# satisfies the forwarder's version floor.
BIN="$TMP/bin"; mkdir -p "$BIN"
CALLS="$TMP/calls"; : > "$CALLS"
cat > "$BIN/hq" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *--version*|version) echo 99.0.0; exit 0 ;;
esac
echo "\$*" >> "$CALLS"
exit 0
EOF
chmod +x "$BIN/hq"
# Keep the stub's mtime in the past so it is never "newer than the stamp".
touch -t 202001010000 "$BIN/hq"

HQROOT="$TMP/hq"
mkdir -p "$HQROOT/core/policies" "$HQROOT/personal/policies" "$HQROOT/companies/acme/policies" "$HQROOT/workspace"
printf -- '---\nid: p1\nenforcement: hard\n---\n\n## Rule\nx\n' > "$HQROOT/core/policies/p1.md"
printf 'requiresHqCli: "0.0.1"\n' > "$HQROOT/core/core.yaml"
# The real generated forwarder, run from the fixture root.
mkdir -p "$HQROOT/core/scripts/lib"
cp "$ROOT/core/scripts/migrate-policy-triggers.sh" "$HQROOT/core/scripts/migrate-policy-triggers.sh"
cp "$ROOT/core/scripts/lib/forwarder.sh" "$HQROOT/core/scripts/lib/forwarder.sh"
cp "$ROOT/core/scripts/lib/hq-cli-floor.sh" "$HQROOT/core/scripts/lib/hq-cli-floor.sh"
# The forwarder sources lib/hq-cli-floor.sh from its own directory; keep that.

calls() { wc -l < "$CALLS" | tr -d ' '; }

env -i PATH="$BIN:/usr/bin:/bin" HOME="$TMP" HQ_ROOT="$HQROOT" CLAUDE_PROJECT_DIR="$HQROOT" bash "$HQROOT/core/scripts/migrate-policy-triggers.sh" --dry-run "$HQROOT/core/policies" </dev/null
[ "$(calls)" = "1" ] || fail "an argument form must always run, got $(calls)"
grep -q -- '--dry-run' "$CALLS" || fail "arguments were not forwarded"

echo "PASS: migrate-policy-triggers.sh forwards an argument form to hq"
