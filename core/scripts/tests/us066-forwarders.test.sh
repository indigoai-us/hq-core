#!/usr/bin/env bash
# hq-core: public
# US-066 forwarders, run against a stub hq or no hq at all:
#   .claude/skills/worktree/worktree.sh, core/scripts/worktree-sweep.sh,
#   .claude/skills/deploy/scripts/shrink-check.sh and og-inject.sh.
# Each one must refuse an hq-cli older than 5.345.311 with exit 127 and one
# line naming the required version, refuse with exit 127 when hq is missing,
# and never run the CLI command in either case. With a current hq it passes
# its arguments through unchanged. The deploy skill's shrink-guard snippet
# must stop the upload on any non-zero guard exit, including 127.
# shellcheck disable=SC2015 # `ok` always returns 0, so `A && ok || no` is safe.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/us066-forwarders-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/empty" "$TMP/cache"

cat >"$TMP/bin/hq" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then printf '%s\n' "${STUB_HQ_VERSION:-5.345.311}"; exit 0; fi
: >"$STUB_DIR/args"
for a in "$@"; do printf '[%s]\n' "$a" >>"$STUB_DIR/args"; done
exit 0
STUB
chmod 755 "$TMP/bin/hq"
export STUB_DIR="$TMP" XDG_CACHE_HOME="$TMP/cache"

pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }

FORWARDERS=(
  ".claude/skills/worktree/worktree.sh|core worktree"
  "core/scripts/worktree-sweep.sh|core worktree-sweep"
  ".claude/skills/deploy/scripts/shrink-check.sh|deploy shrink-check"
  ".claude/skills/deploy/scripts/og-inject.sh|deploy og-inject"
)

for row in "${FORWARDERS[@]}"; do
  rel="${row%%|*}"; cmd="${row#*|}"; name="${rel##*/}"
  script="$ROOT/$rel"

  rm -f "$TMP/args" "$TMP/cache/hq-cli-floor/version"
  PATH="$TMP/bin:$PATH" STUB_HQ_VERSION=5.345.311 bash "$script" --flag "two words" >/dev/null 2>&1
  rc=$?
  args="$(tr '\n' ' ' <"$TMP/args" 2>/dev/null)"
  first="${cmd%% *}"; second="${cmd#* }"
  case "$rc:$args" in
    "0:[$first] "*"[$second] [--flag] [two words] ") ok "$name: current hq gets $cmd with the arguments" ;;
    *) no "$name: current hq gets $cmd with the arguments (rc=$rc args=$args)" ;;
  esac

  rm -f "$TMP/args" "$TMP/cache/hq-cli-floor/version"
  err="$(PATH="$TMP/bin:$PATH" STUB_HQ_VERSION=5.345.310 bash "$script" --flag 2>&1 >/dev/null)"
  rc=$?
  [ "$rc" -eq 127 ] && ok "$name: older hq exits 127" || no "$name: older hq exits 127 (got $rc)"
  [ ! -e "$TMP/args" ] && ok "$name: older hq never runs $cmd" || no "$name: older hq never runs $cmd"
  [ "$(printf '%s\n' "$err" | wc -l | tr -d ' ')" = 1 ] && ok "$name: refusal is one line" || no "$name: refusal is one line: $err"
  case "$err" in *"needs hq-cli >= 5.345.311 (found 5.345.310)"*upgrade*) ok "$name: refusal names the required version" ;; *) no "$name: refusal names the required version: $err" ;; esac

  err="$(PATH="$TMP/empty" "$BASH" "$script" --flag 2>&1 >/dev/null)"
  rc=$?
  [ "$rc" -eq 127 ] && ok "$name: missing hq exits 127" || no "$name: missing hq exits 127 (got $rc)"
  case "$err" in *"requires the hq CLI"*) ok "$name: missing hq says to install it" ;; *) no "$name: missing hq says to install it: $err" ;; esac
done

# worktree.sh under Git Bash: a stub cygpath maps /x to C:/x. The HQ root and
# absolute --source values are converted; relative ones and other flags are not.
mkdir -p "$TMP/cyg"
printf '#!/usr/bin/env bash\n[ "$1" = -m ] && printf "C:%%s\\n" "$2"\n' >"$TMP/cyg/cygpath"
chmod 755 "$TMP/cyg/cygpath"
rm -f "$TMP/args" "$TMP/cache/hq-cli-floor/version"
PATH="$TMP/cyg:$TMP/bin:$PATH" HQ_HOME=/hq bash "$ROOT/.claude/skills/worktree/worktree.sh" \
  --source /abs/repo --name n --source=/abs/two --source rel/repo >/dev/null 2>&1
args="$(tr '\n' ' ' <"$TMP/args" 2>/dev/null)"
expected='[core] [--hq-root] [C:/hq] [worktree] [--source] [C:/abs/repo] [--name] [n] [--source=C:/abs/two] [--source] [rel/repo] '
[ "$args" = "$expected" ] && ok "worktree.sh converts the HQ root and absolute --source values with cygpath" \
  || no "worktree.sh converts the HQ root and absolute --source values with cygpath (got: $args)"
rm -f "$TMP/args"
PATH="$TMP/bin:$PATH" bash "$ROOT/.claude/skills/worktree/worktree.sh" >/dev/null 2>&1
case "$(tr '\n' ' ' <"$TMP/args" 2>/dev/null)" in
  *"[worktree] ") ok "worktree.sh with no arguments passes none" ;;
  *) no "worktree.sh with no arguments passes none" ;;
esac

# The deploy skill's guard snippet: every line that tests SHRINK_RC, run as
# written, must stop with a non-zero exit for 3 and for 127, and let 0 pass.
SKILL="$ROOT/.claude/skills/deploy/SKILL.md"
grep -E '^\[ "\$SHRINK_RC" ' "$SKILL" >"$TMP/guard.sh"
[ -s "$TMP/guard.sh" ] && ok "SKILL.md has the shrink guard stop lines" || no "SKILL.md has the shrink guard stop lines"
for case_rc in 0 3 127; do
  out="$(SHRINK_RC=$case_rc bash -c '. "$1"; echo UPLOAD' _ "$TMP/guard.sh" 2>&1)"
  rc=$?
  case "$case_rc" in
    0) [ "$rc" -eq 0 ] && [ "${out##*$'\n'}" = UPLOAD ] && ok "guard lets a clean check upload" || no "guard lets a clean check upload (rc=$rc out=$out)" ;;
    3) [ "$rc" -eq 3 ] && case "$out" in *UPLOAD*) false ;; *"Do not upload"*) true ;; *) false ;; esac && ok "guard stops an unconfirmed shrink" || no "guard stops an unconfirmed shrink (rc=$rc out=$out)" ;;
    127) [ "$rc" -ne 0 ] && case "$out" in *UPLOAD*) false ;; *"could not run"*"do not upload"*) true ;; *) false ;; esac && ok "guard stops when the check could not run" || no "guard stops when the check could not run (rc=$rc out=$out)" ;;
  esac
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
