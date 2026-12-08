#!/usr/bin/env bash
# hq-core: public
# core/scripts/hq-pr-create.sh fingerprint-only mode (HQ_PR_CREATE_FINGERPRINT_ONLY=1).
# The PostToolUse hook pr-fingerprint-footer.sh was retired to the native hq-hook
# port in US-062: the port leaves a pr-footer request and the HQ daemon adds the
# footer (hq-cli post_m5/pr_footer.rs, src/lib/daemon/hook-requests.ts addPrFooter),
# reading the fingerprint through this mode. The hook's own cases went with it;
# this file keeps the cases that ran the kept wrapper.
# shellcheck disable=SC2015 # `ok` always returns 0, so `A && ok || no` is safe.
set -uo pipefail

for v in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd -P)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/pr-fp-footer-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"

cat >"$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ -z "${STUB_GH_LOG:-}" ] || printf "%s\n" "$*" >>"$STUB_DIR/gh-calls"
case "$1 $2" in
  "pr view") cat "$STUB_DIR/current" ;;
  "pr edit")
    if [ "${STUB_GH_HANG:-}" = 1 ]; then
      while :; do sleep 1; done
    fi
    printf '%s\n' "$*" >>"$STUB_DIR/edits"; cat "$5" >"$STUB_DIR/edited" ;;
esac
STUB
cat >"$TMP/bin/hq" <<'STUB'
#!/usr/bin/env bash
printf x >>"$STUB_DIR/hq-calls"
printf '{"fingerprint":"hqfp1:abc123"}\n'
STUB
chmod 755 "$TMP/bin/gh" "$TMP/bin/hq"
export STUB_DIR="$TMP" PATH="$TMP/bin:$PATH" CLAUDE_PROJECT_DIR="$ROOT" HQ_ROOT="$ROOT" HQ_FINGERPRINT_CACHE_DIR="$TMP/cache"
unset HQ_FINGERPRINT_BIN STUB_GH_HANG

pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }

# Session id: with no payload session id the wrapper reads the ordered list of
# session variables, so a Codex thread or Grok session reuses its cache entry.
nosid=(env -u HQ_SESSION_ID -u CLAUDE_CODE_SESSION_ID -u CLAUDE_SESSION_ID
  -u CODEX_SESSION_ID -u CODEX_THREAD_ID -u GROK_SESSION_ID)
for pair in CODEX_THREAD_ID=thr-1 GROK_SESSION_ID=grok-1; do
  rm -rf "$TMP/cache"; rm -f "$TMP/hq-calls" "$TMP/gh-calls"
  out1="$("${nosid[@]}" "$pair" STUB_GH_LOG=1 HQ_PR_CREATE_FINGERPRINT_ONLY=1 bash "$ROOT/core/scripts/hq-pr-create.sh" </dev/null)"
  out2="$("${nosid[@]}" "$pair" STUB_GH_LOG=1 HQ_PR_CREATE_FINGERPRINT_ONLY=1 bash "$ROOT/core/scripts/hq-pr-create.sh" </dev/null)"
  if [ "$out1" = hqfp1:abc123 ] && [ "$out2" = hqfp1:abc123 ] && [ "$(cat "$TMP/hq-calls")" = x ] && [ ! -f "$TMP/gh-calls" ]; then
    ok "${pair%%=*}: fingerprint-only prints the fingerprint, reuses its cache, starts no gh"
  else
    no "${pair%%=*}: fingerprint-only prints the fingerprint, reuses its cache, starts no gh"
  fi
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
