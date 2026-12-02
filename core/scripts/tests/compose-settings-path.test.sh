#!/usr/bin/env bash
# hq-core: public
# Regression test for compose-settings-path.sh + setup's PATH configuration
# helper and the template settings.json.
#
# Covers the installer→Claude PATH gap: the native installer provisions
# qmd/hq/node into a managed toolchain wired into PATH only via an
# interactive-shell profile block, while .claude/settings.json's env.PATH is
# applied LITERALLY to every hook/subagent shell. Two regressions guarded:
#   1. The shipped template must not hardcode a machine-specific env.PATH
#      (it used to ship homebrew+system dirs with no toolchain — hooks in
#      fresh installs couldn't find qmd until setup.sh re-snapshotted).
#   2. The setup.sh snapshot must include the managed toolchain dirs even
#      when the current session's PATH is missing them (GUI-launched Claude
#      never sources the profile block).

set -euo pipefail

SRC_ROOT="$(git rev-parse --show-toplevel)"
SCRIPT="$SRC_ROOT/core/scripts/compose-settings-path.sh"
TMP="$(mktemp -d)"
TOOLCHAIN="$TMP/toolchain"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $1" >&2; exit 1; }

# ── 1. Template ships no hardcoded env.PATH ─────────────────────────────────

if command -v jq >/dev/null 2>&1; then
  TEMPLATE_PATH="$(jq -r '.env.PATH // empty' "$SRC_ROOT/.claude/settings.json")"
  [[ -z "$TEMPLATE_PATH" ]] ||
    fail "template .claude/settings.json hardcodes env.PATH ($TEMPLATE_PATH) — it must be machine-agnostic; setup.sh/the installer write the real snapshot"
else
  echo "  • template env.PATH check skipped (jq missing)"
fi

# ── 2. User directories named tmp/temp are not temporary roots ──────────────

USER_PATH="/home/u/tmp/bin:/opt/temp/bin:/usr/bin:/bin"
OUT="$(TMPDIR="$TMP" HQ_TOOLCHAIN_DIR="$TMP/no-toolchain" bash "$SCRIPT" "$USER_PATH")"
[[ "$OUT" == "$USER_PATH" ]] ||
  fail "user PATH entries with tmp/temp names were filtered — got: $OUT"

# ── 3. Toolchain dirs on disk but missing from PATH → prepended ─────────────

mkdir -p "$TOOLCHAIN/node/bin" "$TOOLCHAIN/npm-global/bin" "$TOOLCHAIN/git/bin"

BASE="/usr/bin:/bin"
OUT="$(HQ_TOOLCHAIN_DIR="$TOOLCHAIN" bash "$SCRIPT" "$BASE")"

[[ "$OUT" == "$TOOLCHAIN/node/bin:$TOOLCHAIN/npm-global/bin:$TOOLCHAIN/git/bin:$BASE" ]] ||
  fail "toolchain dirs not prepended in installer order — got: $OUT"

# ── 4. Toolchain dirs already on PATH → no duplicates ───────────────────────

OUT="$(HQ_TOOLCHAIN_DIR="$TOOLCHAIN" bash "$SCRIPT" "$OUT")"
NODE_COUNT="$(tr ':' '\n' <<<"$OUT" | grep -cx "$TOOLCHAIN/node/bin")"
[[ "$NODE_COUNT" == "1" ]] || fail "toolchain dir duplicated on re-run — got: $OUT"

# ── 5. Existing order is kept; duplicates and temporary paths are removed ──

NOISY="/user/bin:/usr/bin:/user/bin:$TMP/cache/_npx/abc/bin:/user/run:/bin"
EXPECTED="$TOOLCHAIN/node/bin:$TOOLCHAIN/npm-global/bin:$TOOLCHAIN/git/bin:/user/bin:/usr/bin:/user/run:/bin"
OUT="$(TMPDIR="$TMP" HQ_TOOLCHAIN_DIR="$TOOLCHAIN" bash "$SCRIPT" "$NOISY")"
[[ "$OUT" == "$EXPECTED" ]] ||
  fail "toolchain priority, PATH order, dedupe, and temporary filtering — got: $OUT"

# ── 6. No toolchain on disk → base passes through untouched ─────────────────

OUT="$(HQ_TOOLCHAIN_DIR="$TMP/does-not-exist" bash "$SCRIPT" "$BASE")"
[[ "$OUT" == "$BASE" ]] || fail "base PATH altered without a toolchain on disk — got: $OUT"

# ── 7. setup.sh delegates PATH configuration to the tested helper ──────────

grep -q 'configure-settings-path.sh' "$SRC_ROOT/core/scripts/setup.sh" ||
  fail "setup.sh no longer delegates PATH setup to configure-settings-path.sh"
grep -q 'compose-settings-path.sh' "$SRC_ROOT/core/scripts/configure-settings-path.sh" ||
  fail "PATH configuration helper no longer composes the PATH snapshot"

# ── 8. Windows toolchain under LOCALAPPDATA → its layout is prepended ──────
# feedback_ec9435cd: on Windows the toolchain is %LOCALAPPDATA%\IndigoHQ\toolchain
# with node.exe in node/ and npm shims in npm-prefix/. A GUI-launched session
# lacked hq/qmd/node on PATH because only the macOS root was probed.

WIN_HOME="$TMP/win-home"
WIN_LA="$TMP/Local App Data"
WIN_TC="$WIN_LA/IndigoHQ/toolchain"
mkdir -p "$WIN_HOME" "$WIN_TC/node" "$WIN_TC/npm-prefix" "$WIN_TC/git/cmd"
: > "$WIN_TC/node/node.exe"
OUT="$(env -u HQ_TOOLCHAIN_DIR -u APPDATA HOME="$WIN_HOME" LOCALAPPDATA="$WIN_LA" bash "$SCRIPT" "$BASE")"
[[ "$OUT" == "$WIN_TC/node:$WIN_TC/npm-prefix:$WIN_TC/git/cmd:$BASE" ]] ||
  fail "Windows LOCALAPPDATA toolchain not prepended — got: $OUT"

# Legacy "Indigo HQ" root under APPDATA with node/bin only: node/ itself is
# not added because it holds no node binary.
WIN_AD="$TMP/Roaming"
LEG_TC="$WIN_AD/Indigo HQ/toolchain"
mkdir -p "$LEG_TC/node/bin" "$LEG_TC/npm-global/bin"
OUT="$(env -u HQ_TOOLCHAIN_DIR -u LOCALAPPDATA HOME="$WIN_HOME" APPDATA="$WIN_AD" bash "$SCRIPT" "$BASE")"
[[ "$OUT" == "$LEG_TC/node/bin:$LEG_TC/npm-global/bin:$BASE" ]] ||
  fail "legacy APPDATA toolchain layout wrong — got: $OUT"

# HQ_TOOLCHAIN_DIR still pins the root exactly (no Windows probing).
OUT="$(HQ_TOOLCHAIN_DIR="$TMP/does-not-exist" HOME="$WIN_HOME" LOCALAPPDATA="$WIN_LA" bash "$SCRIPT" "$BASE")"
[[ "$OUT" == "$BASE" ]] || fail "HQ_TOOLCHAIN_DIR override did not suppress Windows probing — got: $OUT"

# ── 9. `~` and `~/` entries are written with HOME expanded ─────────────────
# The .NET SDK puts `~/.dotnet/tools` in /etc/paths.d, so the login PATH that
# setup snapshots holds a literal `~` entry. It is written expanded, and an
# expanded duplicate of an entry already present is dropped.

# Not under a temporary root, which compose-settings-path.sh filters out.
TILDE_HOME="/home/tilde-user"
OUT="$(HOME="$TILDE_HOME" HQ_TOOLCHAIN_DIR="$TMP/does-not-exist" bash "$SCRIPT" "/usr/bin:~/.dotnet/tools:~:$TILDE_HOME/.dotnet/tools:/bin")"
[[ "$OUT" == "/usr/bin:$TILDE_HOME/.dotnet/tools:$TILDE_HOME:/bin" ]] ||
  fail "~ and ~/ PATH entries not expanded with HOME — got: $OUT"
case ":$OUT:" in *":~"*) fail "a ~ entry was left in the composed PATH — got: $OUT" ;; esac

# Other ~ forms, a ~ inside an entry, and every entry when HOME is unset stay as written.
OUT="$(HOME="$TILDE_HOME" HQ_TOOLCHAIN_DIR="$TMP/does-not-exist" bash "$SCRIPT" "~root/bin:~+/bin:/opt/~x:/bin")"
[[ "$OUT" == "~root/bin:~+/bin:/opt/~x:/bin" ]] ||
  fail "non-home ~ forms were rewritten — got: $OUT"
OUT="$(env -u HOME HQ_TOOLCHAIN_DIR="$TMP/does-not-exist" bash "$SCRIPT" "~/.dotnet/tools:/bin")"
[[ "$OUT" == "~/.dotnet/tools:/bin" ]] ||
  fail "~/ entry rewritten with HOME unset — got: $OUT"

# configure-settings-path.sh heals a settings.local.json that already holds a ~ entry.
HEAL_ROOT="$TMP/heal-root"
mkdir -p "$HEAL_ROOT/.claude" "$HEAL_ROOT/core/scripts"
cp "$SRC_ROOT/core/scripts/compose-settings-path.sh" "$HEAL_ROOT/core/scripts/"
printf '%s\n' '{"env":{"PATH":"~/.dotnet/tools:/usr/bin"},"other":1}' > "$HEAL_ROOT/.claude/settings.local.json"
HOME="$TILDE_HOME" HQ_TOOLCHAIN_DIR="$TMP/does-not-exist" \
  bash "$SRC_ROOT/core/scripts/configure-settings-path.sh" "$HEAL_ROOT" "/usr/bin:/bin" >/dev/null
if command -v jq >/dev/null 2>&1; then
  HEALED="$(jq -r '.env.PATH' "$HEAL_ROOT/.claude/settings.local.json")"
  [[ "$HEALED" == "$TILDE_HOME/.dotnet/tools:/usr/bin:/bin" ]] ||
    fail "settings.local.json env.PATH not healed — got: $HEALED"
  [[ "$(jq -r '.other' "$HEAL_ROOT/.claude/settings.local.json")" == "1" ]] ||
    fail "settings.local.json lost an unrelated key while healing env.PATH"
else
  echo "  • settings.local.json heal check skipped (jq missing)"
fi

echo "PASS: compose-settings-path regression suite"
