#!/usr/bin/env bash
# remove-retired-core-hooks.test.sh — regression for retired core hooks that
# `hq rescue` leaves on disk.
#
# Asserts:
#   - released copies of the retired Stop leaf and its helper are removed
#   - --check reports them and exits 1 without deleting anything
#   - a retired path with local edits is kept and named
#   - live core hooks are never touched
#   - a clean tree is a silent no-op, and a second run is a no-op
#   - nothing is deleted through a symlinked core/hooks or core/hooks/Stop
#   - a CRLF copy of a released file still matches
#   - a failed removal is reported and exits 1
#   - master-hook's skip list matches the script's retired Stop leaves
#   - legacy gate entries for this HQ root are removed from the user's Codex
#     hooks file; the user's own hooks and every other entry are kept
#   - a hook-gate.sh entry is removed only when its script is on the retired
#     list and its id matches the script name; a user's own script in
#     .codex/hooks/ run through hook-gate.sh is kept
#   - if the Codex hooks file stops parsing between the count and the clean
#     pass, nothing is written over it and the failure is reported
#   - a retired script still on disk after the file pass (local edits) keeps
#     its hooks.json entry
#   - clean output that does not parse is never moved over hooks.json, and an
#     interrupted clean pass leaves no temp file
#
# Explicitly wired into .github/workflows/pr-checks.yml (tests here are not
# auto-discovered).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRIPT="$ROOT/core/scripts/remove-retired-core-hooks.sh"
FIX="$ROOT/core/scripts/tests/fixtures/retired-core-hooks"
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "ok   [$1]"; }
fail() { FAIL=$((FAIL+1)); echo "FAIL [$1]: $2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Never read or rewrite the real user Codex hooks file.
export CODEX_HOME="$TMP/codex-home-unused"

make_tree() {
  local dir="$1"
  mkdir -p "$dir/core/hooks/Stop"
  cp "$FIX/Stop-70-work-mesh-done.sh.txt" "$dir/core/hooks/Stop/70-work-mesh-done.sh"
  cp "$FIX/work-mesh-done.sh.txt" "$dir/core/hooks/work-mesh-done.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/core/hooks/Stop/70-work-mesh-turn-end.sh"
}

# 1. --check reports and keeps.
T1="$TMP/check"; make_tree "$T1"
out="$(bash "$SCRIPT" "$T1" --check 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && ok "--check exits 1 with retired files present" || fail "--check rc" "got $rc"
case "$out" in
  *"retired file present: core/hooks/Stop/70-work-mesh-done.sh"*"retired file present: core/hooks/work-mesh-done.sh"*)
    ok "--check names both retired files" ;;
  *) fail "--check output" "$out" ;;
esac
[ -f "$T1/core/hooks/Stop/70-work-mesh-done.sh" ] && [ -f "$T1/core/hooks/work-mesh-done.sh" ] \
  && ok "--check deletes nothing" || fail "--check deleted" "a retired file is gone"

# 2. Default mode removes released copies only.
T2="$TMP/remove"; make_tree "$T2"
out="$(bash "$SCRIPT" "$T2" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && ok "remove exits 0" || fail "remove rc" "got $rc"
[ ! -e "$T2/core/hooks/Stop/70-work-mesh-done.sh" ] && [ ! -e "$T2/core/hooks/work-mesh-done.sh" ] \
  && ok "released copies removed" || fail "remove" "retired file still present"
[ -f "$T2/core/hooks/Stop/70-work-mesh-turn-end.sh" ] && ok "live Stop hook kept" || fail "live hook" "removed"
case "$out" in
  *"removed core/hooks/Stop/70-work-mesh-done.sh"*) ok "removal is reported" ;;
  *) fail "removal report" "$out" ;;
esac

# 3. Second run and --check on the cleaned tree are silent no-ops.
out="$(bash "$SCRIPT" "$T2" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "second run is a silent no-op" || fail "idempotent" "rc=$rc out=$out"
out="$(bash "$SCRIPT" "$T2" --check 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "--check on a clean tree exits 0" || fail "clean check" "rc=$rc out=$out"

# 4. Local edits are kept and named.
T4="$TMP/edited"; make_tree "$T4"
printf '# local tweak\n' >> "$T4/core/hooks/Stop/70-work-mesh-done.sh"
out="$(bash "$SCRIPT" "$T4" 2>&1)"
[ -f "$T4/core/hooks/Stop/70-work-mesh-done.sh" ] && ok "edited retired leaf kept" || fail "edited" "removed"
case "$out" in
  *"kept core/hooks/Stop/70-work-mesh-done.sh (local edits"*) ok "edited file is named" ;;
  *) fail "edited report" "$out" ;;
esac
[ ! -e "$T4/core/hooks/work-mesh-done.sh" ] && ok "unedited helper still removed" || fail "helper" "kept"

# 5. A tree without core/ is left alone.
mkdir -p "$TMP/empty"
out="$(bash "$SCRIPT" "$TMP/empty" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "non-HQ root is a no-op" || fail "non-HQ" "rc=$rc out=$out"

# 6. core/hooks/Stop is a symlink into personal/: nothing outside core/hooks
#    is deleted, even a released copy.
T6="$TMP/symstop"; make_tree "$T6"
mkdir -p "$T6/personal/hooks"
mv "$T6/core/hooks/Stop" "$T6/personal/hooks/Stop"
ln -s "$T6/personal/hooks/Stop" "$T6/core/hooks/Stop"
out="$(bash "$SCRIPT" "$T6" 2>&1)"
[ -f "$T6/personal/hooks/Stop/70-work-mesh-done.sh" ] \
  && ok "symlinked core/hooks/Stop: target file kept" || fail "symlinked Stop" "personal copy deleted"
case "$out" in
  *"kept core/hooks/Stop/70-work-mesh-done.sh (outside core/hooks"*) ok "symlinked core/hooks/Stop is reported" ;;
  *) fail "symlinked Stop report" "$out" ;;
esac
[ ! -e "$T6/core/hooks/work-mesh-done.sh" ] && ok "real core/hooks helper still removed" || fail "helper" "kept"
out="$(bash "$SCRIPT" "$T6" --check 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && ok "--check ignores a file outside core/hooks" || fail "symlinked Stop --check" "rc=$rc out=$out"

# 7. core/hooks is a symlink into a company folder: both files kept.
T7="$TMP/symhooks"; make_tree "$T7"
mkdir -p "$T7/companies/example"
mv "$T7/core/hooks" "$T7/companies/example/hooks"
ln -s "$T7/companies/example/hooks" "$T7/core/hooks"
out="$(bash "$SCRIPT" "$T7" 2>&1)"
[ -f "$T7/companies/example/hooks/Stop/70-work-mesh-done.sh" ] && [ -f "$T7/companies/example/hooks/work-mesh-done.sh" ] \
  && ok "symlinked core/hooks: target files kept" || fail "symlinked hooks" "a company file was deleted"
case "$out" in
  *"kept core/hooks/Stop/70-work-mesh-done.sh (outside core/hooks"*"kept core/hooks/work-mesh-done.sh (outside core/hooks"*)
    ok "symlinked core/hooks is reported for both files" ;;
  *) fail "symlinked hooks report" "$out" ;;
esac

# 8. An HQ root reached through a symlink still has its own core/hooks cleaned.
T8="$TMP/realroot"; make_tree "$T8"
ln -s "$T8" "$TMP/linkroot"
bash "$SCRIPT" "$TMP/linkroot" >/dev/null 2>&1
[ ! -e "$T8/core/hooks/Stop/70-work-mesh-done.sh" ] && ok "symlinked HQ root is cleaned" || fail "symlinked root" "leaf kept"

# 9. A CRLF copy of a released file matches and is removed.
T9="$TMP/crlf"; make_tree "$T9"
sed 's/$/\r/' "$FIX/Stop-70-work-mesh-done.sh.txt" > "$T9/core/hooks/Stop/70-work-mesh-done.sh"
grep -q $'\r' "$T9/core/hooks/Stop/70-work-mesh-done.sh" || fail "crlf fixture" "no carriage returns written"
out="$(bash "$SCRIPT" "$T9" 2>&1)"
[ ! -e "$T9/core/hooks/Stop/70-work-mesh-done.sh" ] && ok "CRLF released copy removed" || fail "crlf" "$out"

# 10. A failed removal is reported and exits 1.
T10="$TMP/rmfail"; make_tree "$T10"
mkdir -p "$TMP/fakebin"
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/fakebin/rm"
chmod +x "$TMP/fakebin/rm"
out="$(PATH="$TMP/fakebin:$PATH" bash "$SCRIPT" "$T10" 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && ok "failed removal exits 1" || fail "rm fail rc" "got $rc"
case "$out" in
  *"could not remove core/hooks/Stop/70-work-mesh-done.sh"*) ok "failed removal is reported" ;;
  *) fail "rm fail report" "$out" ;;
esac

# 11. Every retired core/hooks/<event>/ leaf emitted by --list must match
#     hq-cli's real skip lists (never self-compared against core/functions.yaml),
#     and none of those leaves may remain tracked in git.
RETIRED_LIST="$(bash "$SCRIPT" --list)" || fail "retired list" "--list failed"
script_leaves="$(printf '%s\n' "$RETIRED_LIST" | awk '{print $1}' \
  | sed -n 's#^core/hooks/\([^/]*/[^/]*\)$#\1#p' | sort -u)"
shipped_retired_leaf=""
for leaf in $script_leaves; do
  if git -C "$ROOT" ls-files --error-unmatch "core/hooks/$leaf" >/dev/null 2>&1; then
    shipped_retired_leaf="$shipped_retired_leaf core/hooks/$leaf"
  fi
done
[ -z "$shipped_retired_leaf" ] \
  && ok "no retired core/hooks leaf is still tracked in git" \
  || fail "retired leaf still tracked" "$shipped_retired_leaf"

# Locate hq-cli's real skip lists ONLY when HQ_CLI_REPO is given explicitly
# (m-3: standalone runs must not depend on whatever `hq` happens to be
# installed globally on PATH; they compare against the independent fixtures).
cli_repo=""
if [ -n "${HQ_CLI_REPO:-}" ]; then
  if [ -f "$HQ_CLI_REPO/src/lib/hook-engine/coverage.ts" ] \
     && [ -f "$HQ_CLI_REPO/crates/hq-hook/src/dispatch/mod.rs" ] \
     && [ -f "$HQ_CLI_REPO/crates/hq-hook/src/stop/folder_hooks.rs" ]; then
    cli_repo="$HQ_CLI_REPO"
  else
    fail "HQ_CLI_REPO invalid" "HQ_CLI_REPO=$HQ_CLI_REPO does not contain coverage.ts, dispatch/mod.rs, and stop/folder_hooks.rs"
  fi
fi

if [ -n "$cli_repo" ]; then
  cli_coverage_leaves="$(awk '
    /const RETIRED = new Set\(\[/ { in_set = 1 }
    in_set {
      line = $0
      while (match(line, /[\047"][A-Za-z]+\/[^"\047]+[\047"]/)) {
        item = substr(line, RSTART + 1, RLENGTH - 2)
        print item
        line = substr(line, RSTART + RLENGTH)
      }
      if ($0 ~ /\]\)/) in_set = 0
    }
  ' "$cli_repo/src/lib/hook-engine/coverage.ts" | sort -u)"
  cli_dispatch_leaves="$(awk '
    /core\.retain\(/ { in_retain = 1 }
    in_retain {
      line = $0
      if (match(line, /event == "[^"]+"/)) {
        ev = substr(line, RSTART + 10, RLENGTH - 11)
        if (match(line, /file_name\(hook\) == "[^"]+"/)) {
          fn = substr(line, RSTART + 20, RLENGTH - 21)
          print ev "/" fn
        }
      }
      if ($0 ~ /\}\);/ || ($0 ~ /core\.retain\(/ && $0 ~ /\);/)) in_retain = 0
    }
  ' "$cli_repo/crates/hq-hook/src/dispatch/mod.rs" | sort -u)"
  cli_folder_leaves="$(sed -n 's/.*const RETIRED_CORE: &str = "\([^"]*\)".*/Stop\/\1/p' \
    "$cli_repo/crates/hq-hook/src/stop/folder_hooks.rs" | sort -u)"
  script_stop_leaves="$(printf '%s\n' "$script_leaves" | grep '^Stop/' | sort -u || true)"

  missing_cov=""
  for leaf in $script_leaves; do
    printf '%s\n' "$cli_coverage_leaves" | grep -xF "$leaf" >/dev/null || missing_cov="$missing_cov $leaf"
  done
  if [ -n "$script_leaves" ] && [ -z "$missing_cov" ]; then
    ok "every retired core/hooks leaf is in hq-cli coverage.ts RETIRED set"
  else
    fail "hq-cli coverage.ts skip list drift" "missing=[$missing_cov] script=[$script_leaves] coverage=[$cli_coverage_leaves]"
  fi

  missing_disp=""
  for leaf in $script_leaves; do
    printf '%s\n' "$cli_dispatch_leaves" | grep -xF "$leaf" >/dev/null || missing_disp="$missing_disp $leaf"
  done
  if [ -n "$script_leaves" ] && [ -z "$missing_disp" ] && [ "$cli_coverage_leaves" = "$cli_dispatch_leaves" ]; then
    ok "retired core/hooks leaves match hq-cli dispatch/mod.rs skip list"
  else
    fail "hq-cli dispatch/mod.rs skip list drift" "missing=[$missing_disp] coverage=[$cli_coverage_leaves] dispatch=[$cli_dispatch_leaves]"
  fi

  if [ -n "$script_stop_leaves" ] && [ "$script_stop_leaves" = "$cli_folder_leaves" ]; then
    ok "retired Stop core/hooks leaves match hq-cli stop/folder_hooks.rs RETIRED_CORE"
  else
    fail "hq-cli folder_hooks.rs skip list drift" "script_stop=[$script_stop_leaves] folder_hooks=[$cli_folder_leaves]"
  fi
elif [ "${HQ_REQUIRE_CLI_SKIP_LIST:-0}" = "1" ]; then
  fail "hq-cli skip list check" "HQ_REQUIRE_CLI_SKIP_LIST=1 set but HQ_CLI_REPO was not provided"
else
  # Standalone checkout without HQ_CLI_REPO: compare against the independent
  # retired-core-hooks fixture directory (never core/functions.yaml itself and
  # never whatever `hq` happens to be installed globally on PATH).
  fixture_leaves="$(ls "$FIX" 2>/dev/null | sed -n 's/^\([A-Z][A-Za-z]*\)-\(.*\)\.txt$/\1\/\2/p' | sort -u)"
  if [ -n "$script_leaves" ] && [ "$script_leaves" = "$fixture_leaves" ]; then
    ok "retired core/hooks leaves match independent retired-core-hooks fixtures"
  else
    fail "retired fixture drift" "script=[$script_leaves] fixtures=[$fixture_leaves]"
  fi
fi

# 11b. Retired Grok hook files carry released_sha256 so remove-retired-core-hooks.sh removes them.
grok_missing=""
# Read the paths once, then grep a here-string: piping into grep -q under
# pipefail fails at random when the writer is killed by SIGPIPE.
retired_paths="$(printf '%s\n' "$RETIRED_LIST" | awk '{print $1}')"
for rel in .grok/hooks/hq-grok-hook-adapter.sh .grok/hooks/hq-grok-user-bridge.json \
  .grok/hooks/hq-grok-user-bridge.sh .grok/hooks/hq-grok.json; do
  grep -qxF "$rel" <<<"$retired_paths" || grok_missing="$grok_missing $rel"
done
[ -z "$grok_missing" ] && ok "retired .grok/hooks files are on the retired list with released_sha256" \
  || fail "retired .grok/hooks list" "missing:$grok_missing"

# 12. The legacy Codex hook layer is on the retired list, and shipped .codex
#     files are not.
listed="$(printf '%s\n' "$RETIRED_LIST" | awk '{print $1}' | sort -u)"
missing=""
for rel in .codex/hooks.json .codex/hooks/hook-gate.sh \
  .codex/hooks/auto-capture-registry.sh .codex/hooks/auto-checkpoint-trigger.sh \
  .codex/hooks/auto-continue-session.sh .codex/hooks/auto-handoff-trigger.sh \
  .codex/hooks/block-env-dump.sh .codex/hooks/block-hq-glob.sh \
  .codex/hooks/block-hq-grep.sh .codex/hooks/block-inline-story-impl.sh \
  .codex/hooks/block-op-leak.sh .codex/hooks/block-secret-cache-read.sh \
  .codex/hooks/check-update.sh .codex/hooks/context-meter.sh \
  .codex/hooks/detect-secrets.sh .codex/hooks/observe-patterns.sh \
  .codex/hooks/package-scope-gate.sh .codex/hooks/protect-core.sh \
  .codex/hooks/scan-output-secrets.sh .codex/hooks/screenshot-resize-trigger.sh \
  .codex/hooks/sweetheart-encouragement.sh .codex/hooks/warn-cross-company-settings.sh; do
  printf '%s\n' "$listed" | grep -xF "$rel" >/dev/null || missing="$missing $rel"
done
[ -z "$missing" ] && ok "legacy .codex hook files are on the retired list" || fail "legacy .codex list" "missing:$missing"
shipped_listed=""
for rel in $(git -C "$ROOT" ls-files .codex 2>/dev/null); do
  printf '%s\n' "$listed" | grep -xF "$rel" >/dev/null && shipped_listed="$shipped_listed $rel"
done
[ -z "$shipped_listed" ] && ok "no shipped .codex file is on the retired list" || fail "shipped .codex listed" "$shipped_listed"

# 13. A locally edited legacy Codex file is kept and named; live shipped .codex
#     files are left byte-identical.
T13="$TMP/codex"; mkdir -p "$T13/core" "$T13/.codex/hooks"
printf '#!/bin/bash\n# local legacy gate\nexit 0\n' > "$T13/.codex/hooks/hook-gate.sh"
cp "$ROOT/.codex/config.toml" "$T13/.codex/config.toml"
out="$(bash "$SCRIPT" "$T13" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -f "$T13/.codex/hooks/hook-gate.sh" ] && ok "edited legacy Codex gate kept" || fail "edited codex gate" "rc=$rc"
case "$out" in
  *"kept .codex/hooks/hook-gate.sh (local edits"*) ok "edited legacy Codex gate is named" ;;
  *) fail "edited codex report" "$out" ;;
esac
cmp -s "$ROOT/.codex/config.toml" "$T13/.codex/config.toml" \
  && ok "shipped .codex config untouched" || fail "shipped codex" "changed or removed"

# 14. The user's Codex hooks file: legacy gate entries for this HQ root are
#     removed, everything else is kept, --check reports without writing.
if command -v node >/dev/null 2>&1; then
  T14="$TMP/codexhome-root"; mkdir -p "$T14/core"
  T14P="$(cd -P "$T14" && pwd -P)"
  CH14="$TMP/codexhome"; mkdir -p "$CH14"
  cat > "$CH14/hooks.json" <<JSON
{
  "hooks": {
    "PreToolUse": [
      { "matcher": "Bash", "hooks": [
        { "type": "command", "command": "'$T14P/.codex/hooks/hook-gate.sh' detect-secrets '$T14P/.codex/hooks/detect-secrets.sh'", "timeout": 5 },
        { "type": "command", "command": "bash /opt/user/my-own-hook.sh", "timeout": 5 }
      ] },
      { "matcher": "Glob", "hooks": [
        { "type": "command", "command": "'$T14P/.codex/hooks/hook-gate.sh' block-hq-glob '$T14P/.codex/hooks/block-hq-glob.sh'", "timeout": 5 }
      ] }
    ],
    "SessionStart": [
      { "hooks": [
        { "type": "command", "command": "'$T14P/.codex/hooks/hook-gate.sh' example-gate '$T14P/.codex/hooks/example-gate-runner.sh'", "timeout": 5 },
        { "type": "command", "command": "'$T14P/.codex/hooks/hook-gate.sh' my-hook '$T14P/.codex/hooks/my-hook.sh'", "timeout": 5 },
        { "type": "command", "command": "'$T14P/.codex/hooks/hook-gate.sh' detect-secrets '$T14P/.codex/hooks/block-hq-glob.sh'", "timeout": 5 },
        { "type": "command", "command": "'/other/hq/.codex/hooks/hook-gate.sh' detect-secrets '/other/hq/.codex/hooks/detect-secrets.sh'", "timeout": 5 },
        { "type": "command", "command": "/bin/sh \"$T14P/core/scripts/hqd-hook-shim.sh\" --runtime codex", "timeout": 300 }
      ] }
    ],
    "Stop": [
      { "hooks": [
        { "type": "command", "command": "'$T14P/.codex/hooks/hook-gate.sh' auto-checkpoint-trigger '$T14P/.codex/hooks/auto-checkpoint-trigger.sh'", "timeout": 5 }
      ] }
    ]
  }
}
JSON
  before="$(cat "$CH14/hooks.json")"
  out="$(CODEX_HOME="$CH14" bash "$SCRIPT" "$T14" --check 2>&1)"; rc=$?
  [ "$rc" -eq 1 ] && ok "--check exits 1 with legacy entries in the user Codex hooks file" || fail "codex home --check rc" "rc=$rc out=$out"
  case "$out" in
    *"retired Codex hook entries present: 3 in $CH14/hooks.json"*) ok "--check counts the legacy Codex entries" ;;
    *) fail "codex home --check output" "$out" ;;
  esac
  [ "$(cat "$CH14/hooks.json")" = "$before" ] && ok "--check leaves the user Codex hooks file unchanged" || fail "codex home --check" "file changed"

  out="$(CODEX_HOME="$CH14" bash "$SCRIPT" "$T14" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] && ok "cleaning the user Codex hooks file exits 0" || fail "codex home rc" "rc=$rc out=$out"
  case "$out" in
    *"removed 3 retired Codex hook entries from $CH14/hooks.json"*) ok "removal from the user Codex hooks file is reported" ;;
    *) fail "codex home report" "$out" ;;
  esac
  left="$(node -e '
    const d = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    const cmds = Object.entries(d.hooks).flatMap(([e, gs]) => gs.flatMap((g) => g.hooks.map((h) => e + "|" + (g.matcher || "") + "|" + h.command)));
    process.stdout.write(cmds.join("\n"));' "$CH14/hooks.json" 2>&1)"
  expected="PreToolUse|Bash|bash /opt/user/my-own-hook.sh
SessionStart||'$T14P/.codex/hooks/hook-gate.sh' example-gate '$T14P/.codex/hooks/example-gate-runner.sh'
SessionStart||'$T14P/.codex/hooks/hook-gate.sh' my-hook '$T14P/.codex/hooks/my-hook.sh'
SessionStart||'$T14P/.codex/hooks/hook-gate.sh' detect-secrets '$T14P/.codex/hooks/block-hq-glob.sh'
SessionStart||'/other/hq/.codex/hooks/hook-gate.sh' detect-secrets '/other/hq/.codex/hooks/detect-secrets.sh'
SessionStart||/bin/sh \"$T14P/core/scripts/hqd-hook-shim.sh\" --runtime codex"
  [ "$left" = "$expected" ] && ok "user hooks, user gate scripts, mismatched ids, other HQ roots and the global-install entry kept; emptied groups dropped" \
    || fail "codex home kept entries" "got [$left]"
  ls "$T14"/workspace/.hq-update-check/settings-backups/*/codex-hooks.json >/dev/null 2>&1 \
    && ok "user Codex hooks file is backed up before the rewrite" || fail "codex home backup" "no backup written"
  out="$(CODEX_HOME="$CH14" bash "$SCRIPT" "$T14" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ] && ok "second run on the user Codex hooks file is a silent no-op" || fail "codex home idempotent" "rc=$rc out=$out"

  # A user Codex hooks file that holds only legacy entries is removed.
  CH14B="$TMP/codexhome-only"; mkdir -p "$CH14B"
  printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"%s","timeout":5}]}]}}\n' \
    "'$T14P/.codex/hooks/hook-gate.sh' context-meter '$T14P/.codex/hooks/context-meter.sh'" > "$CH14B/hooks.json"
  CODEX_HOME="$CH14B" bash "$SCRIPT" "$T14" >/dev/null 2>&1
  [ ! -e "$CH14B/hooks.json" ] && ok "a user Codex hooks file with only legacy entries is removed" || fail "codex home only-legacy" "file kept"

  # The file stops parsing between the count pass and the clean pass (another
  # tool rewrote it). A node wrapper corrupts the file just before the clean
  # pass runs. Nothing may be written over it, and the failure is reported.
  CH14C="$TMP/codexhome-race"; mkdir -p "$CH14C" "$TMP/racebin"
  printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"%s","timeout":5}]}]}}\n' \
    "'$T14P/.codex/hooks/hook-gate.sh' context-meter '$T14P/.codex/hooks/context-meter.sh'" > "$CH14C/hooks.json"
  REAL_NODE="$(command -v node)"
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = clean ] && printf "{ not json" > "%s"; done\nexec "%s" "$@"\n' \
    "$CH14C/hooks.json" "$REAL_NODE" > "$TMP/racebin/node"
  chmod +x "$TMP/racebin/node"
  out="$(PATH="$TMP/racebin:$PATH" CODEX_HOME="$CH14C" bash "$SCRIPT" "$T14" 2>&1)"; rc=$?
  [ "$rc" -eq 1 ] && ok "a parse failure in the clean pass exits 1" || fail "codex home race rc" "rc=$rc out=$out"
  [ "$(cat "$CH14C/hooks.json")" = "{ not json" ] && ok "a parse failure in the clean pass writes nothing" \
    || fail "codex home race write" "got [$(cat "$CH14C/hooks.json")]"
  case "$out" in
    *"could not clean $CH14C/hooks.json"*) ok "a parse failure in the clean pass is reported" ;;
    *) fail "codex home race report" "$out" ;;
  esac
  ls "$CH14C"/hooks.json.hq-retired-tmp.* >/dev/null 2>&1 && fail "codex home race tmp" "temp file left behind" \
    || ok "a parse failure in the clean pass leaves no temp file"

  # A retired script kept on disk after the file pass (local edits) keeps its
  # hooks.json entry, so the user's edited copy keeps running. An entry whose
  # retired script is gone is still removed.
  T15="$TMP/codexhome-kept-root"; mkdir -p "$T15/core" "$T15/.codex/hooks"
  T15P="$(cd -P "$T15" && pwd -P)"
  printf '#!/bin/bash\n# my edited detect-secrets\nexit 0\n' > "$T15/.codex/hooks/detect-secrets.sh"
  CH15="$TMP/codexhome-kept"; mkdir -p "$CH15"
  printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"%s","timeout":5},{"type":"command","command":"%s","timeout":5}]}]}}\n' \
    "'$T15P/.codex/hooks/hook-gate.sh' detect-secrets '$T15P/.codex/hooks/detect-secrets.sh'" \
    "'$T15P/.codex/hooks/hook-gate.sh' block-hq-glob '$T15P/.codex/hooks/block-hq-glob.sh'" > "$CH15/hooks.json"
  out="$(CODEX_HOME="$CH15" bash "$SCRIPT" "$T15" --check 2>&1)"; rc=$?
  case "$out" in
    *"retired Codex hook entries present: 1 in $CH15/hooks.json"*) ok "--check does not count the entry of a kept retired script" ;;
    *) fail "codex kept-script --check" "rc=$rc out=$out" ;;
  esac
  out="$(CODEX_HOME="$CH15" bash "$SCRIPT" "$T15" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] && [ -f "$T15/.codex/hooks/detect-secrets.sh" ] && ok "edited retired script kept" || fail "codex kept-script rc" "rc=$rc out=$out"
  left="$(node -e '
    const d = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    process.stdout.write(d.hooks.PreToolUse.flatMap((g) => g.hooks.map((h) => h.command)).join("\n"));' "$CH15/hooks.json" 2>&1)"
  [ "$left" = "'$T15P/.codex/hooks/hook-gate.sh' detect-secrets '$T15P/.codex/hooks/detect-secrets.sh'" ] \
    && ok "the entry of a kept retired script stays; the entry of a removed one goes" \
    || fail "codex kept-script entries" "got [$left]"

  # The clean pass writes something that does not parse: it is re-parsed
  # before it replaces hooks.json, so nothing is moved over the file.
  CH16="$TMP/codexhome-badout"; mkdir -p "$CH16" "$TMP/badbin"
  printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"%s","timeout":5}]}]}}\n' \
    "'$T14P/.codex/hooks/hook-gate.sh' context-meter '$T14P/.codex/hooks/context-meter.sh'" > "$CH16/hooks.json"
  before16="$(cat "$CH16/hooks.json")"
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = clean ] && { printf "{ broken"; exit 0; }; done\nexec "%s" "$@"\n' \
    "$REAL_NODE" > "$TMP/badbin/node"
  chmod +x "$TMP/badbin/node"
  out="$(PATH="$TMP/badbin:$PATH" CODEX_HOME="$CH16" bash "$SCRIPT" "$T14" 2>&1)"; rc=$?
  [ "$rc" -eq 1 ] && [ "$(cat "$CH16/hooks.json")" = "$before16" ] \
    && ok "unparseable clean output is not moved over hooks.json" || fail "codex bad output" "rc=$rc file=[$(cat "$CH16/hooks.json")]"
  ls "$CH16"/hooks.json.hq-retired-tmp.* >/dev/null 2>&1 && fail "codex bad output tmp" "temp file left behind" \
    || ok "unparseable clean output leaves no temp file"

  # Interrupted during the clean pass: the temp file is removed on exit and
  # hooks.json is unchanged.
  CH17="$TMP/codexhome-interrupt"; mkdir -p "$CH17" "$TMP/slowbin"
  cp "$CH16/hooks.json" "$CH17/hooks.json"
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = clean ] && sleep 2; done\nexec "%s" "$@"\n' \
    "$REAL_NODE" > "$TMP/slowbin/node"
  chmod +x "$TMP/slowbin/node"
  PATH="$TMP/slowbin:$PATH" CODEX_HOME="$CH17" bash "$SCRIPT" "$T14" >/dev/null 2>&1 &
  pid17=$!
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    ls "$CH17"/hooks.json.hq-retired-tmp.* >/dev/null 2>&1 && break
    sleep 0.1
  done
  kill -TERM "$pid17" 2>/dev/null
  wait "$pid17"; rc=$?
  [ "$rc" -ne 0 ] && [ "$(cat "$CH17/hooks.json")" = "$before16" ] \
    && ok "an interrupted clean pass leaves hooks.json unchanged" || fail "codex interrupt" "rc=$rc file=[$(cat "$CH17/hooks.json")]"
  ls "$CH17"/hooks.json.hq-retired-tmp.* >/dev/null 2>&1 && fail "codex interrupt tmp" "temp file left behind" \
    || ok "an interrupted clean pass removes its temp file"
else
  echo "skip [14] node is not installed"
fi

# 18. The retired list comes from core/functions.yaml. Without the manifest the
#     script removes nothing and exits 1.
T18="$TMP/no-manifest"; make_tree "$T18"
out="$(HQ_FUNCTION_MANIFEST="$TMP/absent-functions.yaml" bash "$SCRIPT" "$T18" 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && ok "a missing manifest exits 1" || fail "missing manifest rc" "got $rc"
[ -f "$T18/core/hooks/Stop/70-work-mesh-done.sh" ] && [ -f "$T18/core/hooks/work-mesh-done.sh" ] \
  && ok "a missing manifest removes nothing" || fail "missing manifest" "a retired file is gone"
case "$out" in
  *"cannot read the function manifest"*) ok "a missing manifest is reported" ;;
  *) fail "missing manifest report" "$out" ;;
esac

# 19. Only a removed entry that carries released_sha256 is deleted. A removed
#     entry without one, a retiring entry and a live entry are left alone, and
#     a path that leaves the HQ root is never read from the manifest.
T19="$TMP/manifest-rules"; make_tree "$T19"
sum_stop="$(tr -d '\r' < "$FIX/Stop-70-work-mesh-done.sh.txt" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -c1-64)"
sum_helper="$(tr -d '\r' < "$FIX/work-mesh-done.sh.txt" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -c1-64)"
M19="$TMP/functions-19.yaml"
{
  printf 'schema: 1\nfunctions:\n'
  printf '  - {"id": "core/hooks/Stop/70-work-mesh-done.sh", "kind": "hook", "owner": "core/hooks/Stop/70-work-mesh-done.sh", "runtimes": ["all"], "hot_path": "turn", "state": "removed", "replaced_by": "core/hooks/Stop/70-work-mesh-turn-end.sh", "released_sha256": ["%s"]}\n' "$sum_stop"
  printf '  - {"id": "core/hooks/work-mesh-done.sh", "kind": "hook", "owner": "core/hooks/work-mesh-done.sh", "runtimes": ["all"], "hot_path": "hook-helper", "state": "removed", "replaced_by": "core/hooks/Stop/70-work-mesh-turn-end.sh"}\n'
  printf '  - {"id": "core/hooks/Stop/70-work-mesh-turn-end.sh", "kind": "hook", "owner": "core/hooks/Stop/70-work-mesh-turn-end.sh", "runtimes": ["all"], "hot_path": "turn", "state": "live"}\n'
  printf '  - {"id": "../outside.sh", "kind": "hook", "owner": "../outside.sh", "runtimes": ["all"], "hot_path": "cold", "state": "removed", "replaced_by": "nothing", "released_sha256": ["%s"]}\n' "$sum_helper"
} > "$M19"
cp "$FIX/work-mesh-done.sh.txt" "$TMP/outside.sh"
listed19="$(HQ_FUNCTION_MANIFEST="$M19" bash "$SCRIPT" --list)"
[ "$listed19" = "core/hooks/Stop/70-work-mesh-done.sh $sum_stop" ] \
  && ok "--list holds only removed entries with a released sha256 inside the root" || fail "manifest list" "[$listed19]"
out="$(HQ_FUNCTION_MANIFEST="$M19" bash "$SCRIPT" "$T19" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$T19/core/hooks/Stop/70-work-mesh-done.sh" ] \
  && ok "a removed entry with a matching released sha256 is deleted" || fail "manifest remove" "rc=$rc out=$out"
[ -f "$T19/core/hooks/work-mesh-done.sh" ] && ok "a removed entry without released_sha256 is kept" || fail "manifest keep" "deleted"
[ -f "$T19/core/hooks/Stop/70-work-mesh-turn-end.sh" ] && ok "a live entry is kept" || fail "manifest live" "deleted"
[ -f "$TMP/outside.sh" ] && ok "a path outside the root is never touched" || fail "manifest outside" "deleted"

# 20. The shipped manifest still carries the released copies of both retired
#     core hooks and of the legacy Codex layer: 25 released copies of 24 paths
#     when the list moved into the manifest. The list only grows.
shipped_paths="$(printf '%s\n' "$RETIRED_LIST" | awk '{print $1}' | sort -u | grep -c .)"
shipped_copies="$(printf '%s\n' "$RETIRED_LIST" | grep -c .)"
[ "$shipped_paths" -ge 24 ] && [ "$shipped_copies" -ge 25 ] \
  && ok "the shipped manifest lists at least 25 released copies of 24 retired paths" || fail "shipped list size" "paths=$shipped_paths copies=$shipped_copies"
printf '%s\n' "$RETIRED_LIST" | grep -xF "core/hooks/Stop/70-work-mesh-done.sh $sum_stop" >/dev/null \
  && ok "the shipped manifest lists the released Stop leaf" || fail "shipped Stop leaf" "not listed with $sum_stop"

# 21. A removed core script that carries released_sha256 in the shipped
#     manifest is deleted from an install when it matches the released copy,
#     and kept when it was edited.
T21="$TMP/removed-script"; mkdir -p "$T21/core/scripts"
cp "$FIX/benchmark-turn-timing.sh.txt" "$T21/core/scripts/benchmark-turn-timing.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T21/core/scripts/hq-session.sh"
out="$(bash "$SCRIPT" "$T21" --check 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && [ -f "$T21/core/scripts/benchmark-turn-timing.sh" ] \
  && ok "--check reports a released copy of a removed core script and keeps it" || fail "removed script check" "rc=$rc out=$out"
out="$(bash "$SCRIPT" "$T21" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$T21/core/scripts/benchmark-turn-timing.sh" ] && [ -f "$T21/core/scripts/hq-session.sh" ] \
  && ok "a released copy of a removed core script is deleted; a live script is kept" || fail "removed script" "rc=$rc out=$out"
printf '#!/usr/bin/env bash\n# my own benchmark\nexit 0\n' > "$T21/core/scripts/benchmark-turn-timing.sh"
out="$(bash "$SCRIPT" "$T21" 2>&1)"; rc=$?
[ -f "$T21/core/scripts/benchmark-turn-timing.sh" ] && ok "an edited copy of a removed core script is kept" || fail "edited removed script" "deleted"
case "$out" in
  *"kept core/scripts/benchmark-turn-timing.sh (local edits"*) ok "the kept script is named" ;;
  *) fail "edited removed script report" "$out" ;;
esac

# 22. A manifest with no removed entry that carries released_sha256 is
#     reported and exits 1, in the default mode and with --list.
T22="$TMP/empty-list"; make_tree "$T22"
M22="$TMP/functions-22.yaml"
printf 'schema: 1\nfunctions:\n  - {"id": "core/hooks/Stop/70-work-mesh-turn-end.sh", "kind": "hook", "owner": "core/hooks/Stop/70-work-mesh-turn-end.sh", "runtimes": ["all"], "hot_path": "turn", "state": "live"}\n' > "$M22"
out="$(HQ_FUNCTION_MANIFEST="$M22" bash "$SCRIPT" "$T22" 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && [ -f "$T22/core/hooks/Stop/70-work-mesh-done.sh" ] \
  && ok "a manifest with no removed released file exits 1 and removes nothing" || fail "empty list" "rc=$rc out=$out"
case "$out" in
  *"lists no removed file with a released sha256"*) ok "the empty list is reported" ;;
  *) fail "empty list report" "$out" ;;
esac
HQ_FUNCTION_MANIFEST="$M22" bash "$SCRIPT" --list >/dev/null 2>&1; rc=$?
[ "$rc" -eq 1 ] && ok "--list exits 1 on an empty list" || fail "empty --list rc" "got $rc"

# 23. No path the cleanup deletes on installs exists in this repository: a
#     removed file that came back would ship and then be deleted on update.
back=""
while read -r rel _; do
  [ -n "$rel" ] || continue
  if [ -e "$ROOT/$rel" ]; then back="$back $rel"; fi
done <<EOF
$RETIRED_LIST
EOF
[ -z "$back" ] && ok "no removed file with a released sha256 exists in the repository" || fail "removed file is back" "$back"

# 24. Retired SessionStart conduct-reap hook and helper script (removed in
#     hq-core-staging #1253 / v16.0.0-beta.62): released copies on older
#     installs are pruned, while user files next to them and locally edited
#     copies stay untouched.
T24="$TMP/conduct-reap"
mkdir -p "$T24/core/hooks/SessionStart" "$T24/core/scripts"
cp "$FIX/SessionStart-40-conduct-reap.sh.txt" "$T24/core/hooks/SessionStart/40-conduct-reap.sh"
cp "$FIX/conduct-reap.sh.txt" "$T24/core/scripts/conduct-reap.sh"
printf '#!/usr/bin/env bash\n# user custom hook next to retired hook\nexit 0\n' > "$T24/core/hooks/SessionStart/99-user-session-start.sh"
printf '#!/usr/bin/env bash\n# user custom script next to retired script\nexit 0\n' > "$T24/core/scripts/user-custom.sh"
out="$(bash "$SCRIPT" "$T24" --check 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && [ -f "$T24/core/hooks/SessionStart/40-conduct-reap.sh" ] && [ -f "$T24/core/scripts/conduct-reap.sh" ] \
  && ok "--check reports retired 40-conduct-reap.sh and conduct-reap.sh without deleting" \
  || fail "conduct-reap --check" "rc=$rc out=$out"
out="$(bash "$SCRIPT" "$T24" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] \
  && [ ! -e "$T24/core/hooks/SessionStart/40-conduct-reap.sh" ] \
  && [ ! -e "$T24/core/scripts/conduct-reap.sh" ] \
  && [ -f "$T24/core/hooks/SessionStart/99-user-session-start.sh" ] \
  && [ -f "$T24/core/scripts/user-custom.sh" ] \
  && ok "released 40-conduct-reap.sh and conduct-reap.sh are removed while adjacent user files stay" \
  || fail "conduct-reap remove" "rc=$rc out=$out"
printf '#!/usr/bin/env bash\n# local edit to conduct-reap\nexit 0\n' > "$T24/core/hooks/SessionStart/40-conduct-reap.sh"
out="$(bash "$SCRIPT" "$T24" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -f "$T24/core/hooks/SessionStart/40-conduct-reap.sh" ] \
  && ok "locally edited 40-conduct-reap.sh is kept" \
  || fail "conduct-reap edited" "rc=$rc out=$out"
case "$out" in
  *"kept core/hooks/SessionStart/40-conduct-reap.sh (local edits"*) ok "locally edited 40-conduct-reap.sh is named" ;;
  *) fail "conduct-reap edited report" "$out" ;;
esac

echo "remove-retired-core-hooks: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
