#!/usr/bin/env bash
# hq-core: public
# Verify the session forwarder and startwork orient from external working
# directories. The test hq entry records forwarding and dispatches orient to
# the fixture binder. The optional native roundtrip uses the installed CLI.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "$HERE/.." && pwd)"
. "$HERE/lib/session-native-prerequisite.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
unset HQ_SESSION_ID CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CODEX_SESSION_ID \
      CODEX_THREAD_ID GROK_SESSION_ID ANTIGRAVITY_CONVERSATION_ID HQ_FLEET_SESSION_ID \
      HQ_ROOT CLAUDE_PROJECT_DIR || true

FIX="$TMP/hq"
CO=acme
mkdir -p "$FIX/companies/$CO" "$FIX/core/scripts/lib" "$FIX/core/workers" "$FIX/workspace/sessions" "$FIX/sub/dir" "$TMP/outside" "$TMP/bin"
cp "$SRC/hq-session.sh" "$SRC/work-mesh-live-bind-trusted.sh" "$SRC/startwork-context.sh" "$FIX/core/scripts/"
cp "$SRC/lib/"*.sh "$FIX/core/scripts/lib/"
printf 'companies:\n  %s:\n    name: Acme\n    path: companies/%s\n' "$CO" "$CO" > "$FIX/companies/manifest.yaml"

printf 'version: 1\n' > "$FIX/core/core.yaml"
export FIXTURE_SESSION_ARGS="$TMP/session-args"
cat > "$TMP/bin/hq" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = core ] && [ "${2:-}" = --hq-root ] && [ "${4:-}" = work-mesh-bind-trusted ]; then
  root="$3"; shift 4
  HQ_ROOT="$root" exec bash "$root/core/scripts/work-mesh-live-bind-trusted.sh" "$@"
fi
if [ -n "${FIXTURE_NATIVE_HQ:-}" ]; then
  exec "$FIXTURE_NATIVE_HQ" "$@"
fi
if [ "${1:-}" = --version ]; then
  printf 'hq CLI v%s (bundle 9.0.0)\n' "${FIXTURE_CLI_VERSION:-5.345.309}"
  exit 0
fi
if [ "${1:-}" = session ] && [ "${2:-}" = --help ]; then
  printf '%s\n' "${FIXTURE_CLI_HELP:-hq session current [--session-id <id>]}"
  exit 0
fi
printf '%s\0' "$HQ_ROOT" "$@" > "$FIXTURE_SESSION_ARGS"
exit "${FIXTURE_SESSION_EXIT:-0}"
STUB
chmod +x "$TMP/bin/hq"
export HOME="$TMP/home" TMPDIR="$TMP"
mkdir -p "$HOME"
S="$FIX/core/scripts/hq-session.sh"

for where in "$FIX" "$FIX/sub/dir" "$TMP/outside"; do
  (cd "$where" && PATH="$TMP/bin:$PATH" CLAUDE_PROJECT_DIR="$TMP/outside" \
    bash "$S" --session-id fixture get 'one argument') || fail "forwarding failed from $where"
  printf '%s\0' "$FIX" session --session-id fixture get 'one argument' > "$TMP/expected-args"
  cmp -s "$TMP/expected-args" "$FIXTURE_SESSION_ARGS" || fail "forwarded arguments or root differ from $where"
done
rc=0
HQ_ROOT="$TMP/outside" PATH="$TMP/bin:$PATH" FIXTURE_SESSION_EXIT=7 bash "$S" current || rc=$?
[ "$rc" -eq 7 ] || fail "forwarder lost the native exit code: $rc"
printf '%s\0' "$TMP/outside" session current > "$TMP/expected-args"
cmp -s "$TMP/expected-args" "$FIXTURE_SESSION_ARGS" || fail 'forwarder lost explicit HQ_ROOT'

rm "$FIXTURE_SESSION_ARGS"
no_hq_bin="$TMP/no-hq-bin"
mkdir -p "$no_hq_bin"
ln -s "$(command -v dirname)" "$no_hq_bin/dirname"
bash_bin="$(command -v bash)"
check_denial() {
  local rc=0
  "$@" "$bash_bin" "$S" --session-id fixture get note >"$TMP/denial.out" 2>"$TMP/denial.err" || rc=$?
  [ "$rc" -eq 1 ] || fail "unsupported CLI returned $rc"
  [ ! -s "$TMP/denial.out" ] && [ ! -e "$FIXTURE_SESSION_ARGS" ] || fail 'unsupported CLI ran the session command'
  grep -Fq 'requires hq-cli >= 5.345.309' "$TMP/denial.err" || fail 'forwarder did not report the CLI prerequisite'
}
check_denial env PATH="$no_hq_bin"
check_denial env PATH="$TMP/bin:$PATH" FIXTURE_CLI_VERSION=5.345.308
check_denial env PATH="$TMP/bin:$PATH" FIXTURE_CLI_VERSION=5.345.309-beta.1
check_denial env PATH="$TMP/bin:$PATH" FIXTURE_CLI_HELP='unrelated help'
echo '  ok: forwarder root, arguments, status and prerequisite'

native_hq=""
if session_native_available "$SRC/lib/hq-cli-floor.sh" hq-session-outside-root; then
  native_hq="$(command -v hq)"
  for where in "$FIX" "$FIX/sub/dir" "$TMP/outside"; do
    sid="s-$(basename "$where")"
    mkdir -p "$FIX/workspace/sessions/$sid"
    printf 'session_id: %s\n' "$sid" > "$FIX/workspace/sessions/$sid/meta.yaml"
    (cd "$where" && bash "$S" --session-id "$sid" set note hello) || fail "set failed from $where"
    got="$(cd "$where" && CLAUDE_PROJECT_DIR="$TMP/outside" bash "$S" --session-id "$sid" get note)" || fail "get failed from $where"
    [ "$got" = hello ] || fail "get from $where returned '$got'"
    echo "  ok: hq-session set/get from $where"
  done
fi

orient() {
  (cd "$1" && PATH="$TMP/bin:$PATH" FIXTURE_NATIVE_HQ="$native_hq" HQ_WORK_MESH_RECONCILE_STUB=1     bash "$FIX/core/scripts/startwork-context.sh" orient --company "$CO" --session-id "$2")
}
if [ -n "$native_hq" ]; then
  for where in "$FIX" "$FIX/sub/dir" "$TMP/outside"; do
    sid="o-$(basename "$where")"
    out="$(orient "$where" "$sid" 2>&1)" || fail "orient failed from $where: $out"
    grep -q "^Bound: session $sid company_slug=$CO" <<<"$out" || fail "orient from $where did not bind: $(head -3 <<<"$out")"
    echo "  ok: orient bind from $where"
  done
fi

# Exit 4 must say what went wrong: break the binder and expect its stderr.
printf '#!/usr/bin/env bash\necho "boom: binder exploded" >&2\nexit 7\n' > "$FIX/core/scripts/work-mesh-live-bind-trusted.sh"
rc=0; err="$(orient "$TMP/outside" o-fail 2>&1 >/dev/null)" || rc=$?
[ "$rc" = 4 ] || fail "expected exit 4, got $rc"
grep -q "bind failed for '$CO' (root: $FIX)" <<<"$err" || fail "exit 4 message lacks root: $err"
grep -q 'boom: binder exploded' <<<"$err" || fail "exit 4 message lacks the binder's error: $err"
echo "  ok: orient exit 4 reports the cause"
echo "PASS: hq-session-outside-root"
