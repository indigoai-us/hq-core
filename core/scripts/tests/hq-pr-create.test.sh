#!/usr/bin/env bash
# hq-core: public
# Tests for core/scripts/hq-pr-create.sh (forwarder to hq core pr-create).
# shellcheck disable=SC2015 # `ok` always returns 0, so `A && ok || no` is safe.
set -uo pipefail

for v in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
WRAP="$ROOT/core/scripts/hq-pr-create.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/hq-pr-create-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }

# 1. Forwarder refusal on older hq CLI
mkdir -p "$TMP/oldbin"
cat >"$TMP/oldbin/hq" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = "--version" ] && { echo "5.345.311"; exit 0; }
echo "unexpected-call" >&2
exit 99
STUB
chmod 755 "$TMP/oldbin/hq"
rc=0
err="$(PATH="$TMP/oldbin:/usr/bin:/bin" bash "$WRAP" --body "hi" 2>&1 >/dev/null)" || rc=$?
[ "$rc" -eq 127 ] && ok "older hq exits 127" || no "older hq exits 127 (got $rc)"
printf '%s\n' "$err" | grep -Fq "5.345.312" && ok "older hq names floor 5.345.312" || no "older hq names floor 5.345.312"

# 2. Skip live native checks if installed hq is older than 5.345.312
# shellcheck source=../lib/hq-cli-floor.sh
. "$ROOT/core/scripts/lib/hq-cli-floor.sh"
if ! command -v hq >/dev/null 2>&1 || ! hq_cli_floor_check "hq-pr-create.test.sh" "5.345.312" >/dev/null 2>&1; then
  printf 'SKIP: installed hq is older than 5.345.312 (%d forwarder checks passed)\n' "$pass"
  [ "$fail" -eq 0 ]
  exit $?
fi

mkdir -p "$TMP/bin" "$TMP/root/core/settings" "$TMP/root/personal/settings" "$TMP/root/workspace/scratch"
cat >"$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
: >"$STUB_DIR/args"
: >"$STUB_DIR/body"
while [ "$#" -gt 0 ]; do
  printf '[%s]\n' "$1" >>"$STUB_DIR/args"
  case "$1" in
    --body) printf '%s' "$2" >"$STUB_DIR/body"; printf '[%s]\n' "$2" >>"$STUB_DIR/args"; shift ;;
    --body-file) if [ "$2" = - ]; then cat >"$STUB_DIR/body"; else cp "$2" "$STUB_DIR/body"; fi; printf '[%s]\n' "$2" >>"$STUB_DIR/args"; shift ;;
  esac
  shift
done
echo "https://github.com/o/r/pull/7"
STUB
chmod 755 "$TMP/bin/gh"

export STUB_DIR="$TMP" PATH="$TMP/bin:$PATH" HQ_ROOT="$TMP/root"

out="$(bash "$WRAP" -R o/r --title "a title" --body "hello" 2>/dev/null)"
[ "$out" = "https://github.com/o/r/pull/7" ] && ok "gh output unchanged" || no "gh output unchanged"
grep -qx '\[a title\]' "$TMP/args" && ok "arg with spaces verbatim" || no "arg with spaces verbatim"
grep -qx '\[--draft\]' "$TMP/args" && ok "adds --draft by default" || no "adds --draft by default"
grep -Fq "hello" "$TMP/body" && ok "--body reaches gh on stdin" || no "--body reaches gh on stdin"

bash "$WRAP" --body="x y" >/dev/null 2>&1
grep -Fq "x y" "$TMP/body" && ok "--body= form" || no "--body= form"

bash "$WRAP" -b "short" >/dev/null 2>&1
grep -Fq "short" "$TMP/body" && ok "-b form" || no "-b form"

printf 'from file\n' >"$TMP/root/workspace/scratch/b.md"
bash "$WRAP" --body-file "$TMP/root/workspace/scratch/b.md" >/dev/null 2>&1
grep -Fq "from file" "$TMP/body" && ok "--body-file form" || no "--body-file form"
[ "$(cat "$TMP/root/workspace/scratch/b.md")" = "from file" ] && ok "source body file untouched" || no "source body file untouched"

printf 'piped' | bash "$WRAP" -F - >/dev/null 2>&1
grep -Fq "piped" "$TMP/body" && ok "-F - stdin" || no "-F - stdin"

bash "$WRAP" --body $'keep\n\n---\nHQ-Fingerprint: hqfp1:existing' >/dev/null 2>&1
count="$(grep -c '^HQ-Fingerprint:' "$TMP/body")"
[ "$count" -eq 1 ] && ok "existing footer not duplicated" || no "existing footer not duplicated (count=$count)"

printf 'enabled: false\n' >"$TMP/root/personal/settings/fingerprint.yaml"
bash "$WRAP" --body "no-fp" >/dev/null 2>&1
! grep -q '^HQ-Fingerprint:' "$TMP/body" && ok "setting off omits footer" || no "setting off omits footer"
rm -f "$TMP/root/personal/settings/fingerprint.yaml"

rc=0
bash "$WRAP" --body "a" --body-file "$TMP/root/workspace/scratch/b.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 64 ] && ok "mixed --body and --body-file refused (exit 64)" || no "mixed --body and --body-file refused (got $rc)"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
