#!/usr/bin/env bash
# deploy-summary-og-tags.test.sh
#
# Regression: pages deployed through the /deploy fast path (deploy-summary.sh)
# shipped with no og:/twitter: tags, so Slack and iMessage drew a link card
# with a title and a blank grey image box. The full /deploy flow ran
# og-inject.sh before upload; the fast path never did.
#
# Second regression: redeploying an app the owner had made public forced the
# company gate back on.
#
# This runs the real deploy-summary.sh end to end against a stub `hq` CLI and
# a stub `curl`, then opens the tarball that was actually handed to
# `hq deploy upload` and checks the served index.html. og-inject.sh forwards to
# `hq deploy og-inject`, so the stub hands `--version` and that one command to
# the real hq-cli (5.345.311 or later) found on PATH before the stub, and skips
# when there is none.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_ROOT="$(cd "$HERE/../../../../.." && pwd)"
SCRIPT="$SRC_ROOT/.claude/skills/project-summary/scripts/deploy-summary.sh"
FAIL=0
pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAIL=1; }

for dep in jq node tar; do
  command -v "$dep" >/dev/null 2>&1 || { echo "SKIP: needs $dep"; exit 0; }
done
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found"; exit 1; }
REAL_HQ="$(command -v hq 2>/dev/null)" || {
  echo "SKIP: needs hq-cli 5.345.311 or later on PATH (og-inject runs in the CLI)"
  exit 0
}

TMP="$(mktemp -d "${TMPDIR:-/tmp}/deploy-summary-og.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# Fake HQ root: the real deploy scripts plus a manifest naming one company.
mkdir -p "$TMP/hq/.claude/skills" "$TMP/hq/companies" "$TMP/bin"
ln -s "$SRC_ROOT/.claude/skills/deploy" "$TMP/hq/.claude/skills/deploy"
# deploy-summary.sh runs the hq-cli version check from core/scripts.
mkdir -p "$TMP/hq/core/scripts"
: > "$TMP/hq/.claude/CLAUDE.md"   # HQ-root markers: .claude/CLAUDE.md and core/
ln -s "$SRC_ROOT/core/scripts/hq-cli-floor-check.sh" "$TMP/hq/core/scripts/hq-cli-floor-check.sh"
ln -s "$SRC_ROOT/core/scripts/lib" "$TMP/hq/core/scripts/lib"
cat > "$TMP/hq/companies/manifest.yaml" <<'YAML'
companies:
  acme:
    cloud_uid: cmp_ACME
YAML

# Stub hq CLI. Behavior comes from env: STUB_EXISTING (empty|company|public).
cat > "$TMP/bin/hq" <<'STUB'
#!/usr/bin/env bash
log="$STUB_DIR/calls.log"
echo "$*" >> "$log"
if [ "${1:-}" = --version ] && [ -n "${STUB_HQ_OLD:-}" ]; then echo 5.345.310; exit 0; fi
case "$1 ${2:-}" in
  "--version "*|"deploy og-inject") exec "$STUB_REAL_HQ" "$@" ;;
esac
[ "$1" = deploy ] || exit 1
shift
sub=acme-summary
url="https://$sub.hq.work"
case "$1" in
  list)
    if [ -n "${STUB_EXISTING:-}" ]; then
      printf '{"apps":[{"id":"app_1","name":"%s","subdomain":"%s","url":"%s"}]}\n' "$2" "$sub" "$url"
    else
      echo '{"apps":[]}'
    fi ;;
  create)
    printf '{"id":"app_1","subdomain":"%s","url":"%s"}\n' "$sub" "$url" ;;
  inspect)
    mode="$(cat "$STUB_DIR/mode" 2>/dev/null || echo "${STUB_EXISTING:-public}")"
    printf '{"id":"app_1","accessMode":"%s","passwordProtected":false}\n' "$mode" ;;
  access)
    if [ "$3" = get ] || [ "$2" = get ]; then
      echo '{"company":"acme","app":"app_1","policy":{"mode":"company","companyUid":"cmp_ACME"}}'
    else
      echo company > "$STUB_DIR/mode"
      echo '{}'
    fi ;;
  upload)
    cp "$3" "$STUB_DIR/uploaded.tgz"
    printf '{"url":"%s"}\n' "$url" ;;
  *) exit 1 ;;
esac
STUB
# Stub curl: the anonymous edge redirects to sign-in when the app is gated.
cat > "$TMP/bin/curl" <<'STUB'
#!/usr/bin/env bash
mode="$(cat "$STUB_DIR/mode" 2>/dev/null || echo "${STUB_EXISTING:-public}")"
[ "$mode" = public ] && printf 200 || printf 302
STUB
chmod +x "$TMP/bin/hq" "$TMP/bin/curl"

run_case() {
  local name="$1" existing="$2" old="${3:-}"
  local dir="$TMP/$name"
  mkdir -p "$dir/build" "$dir/stub"
  cat > "$dir/build/index.html" <<'HTML'
<!doctype html>
<html><head><meta charset="utf-8"><title>Acme plan summary</title></head>
<body><h1>Acme plan summary</h1><p>What we are building next.</p></body></html>
HTML
  STUB_DIR="$dir/stub" STUB_EXISTING="$existing" STUB_REAL_HQ="$REAL_HQ" STUB_HQ_OLD="$old" \
    XDG_CACHE_HOME="$dir/cache" PATH="$TMP/bin:$PATH" \
    HQ_ROOT="$TMP/hq" HQ_DEPLOY_API="https://api.hq.work" \
    HQ_DEPLOY_GATE_ATTEMPTS=1 HQ_DEPLOY_GATE_SLEEP_SECS=0 \
    bash "$SCRIPT" "$dir/build" acme-summary acme > "$dir/out.txt" 2> "$dir/err.txt"
  echo $? > "$dir/rc"
  mkdir -p "$dir/served"
  [ -f "$dir/stub/uploaded.tgz" ] && tar -xzf "$dir/stub/uploaded.tgz" -C "$dir/served" 2>/dev/null
}

served_meta() { grep -o "<meta [^>]*$2[^>]*>" "$TMP/$1/served/index.html" 2>/dev/null | head -1; }

# --- case 1: fresh fast-path deploy of a new company app -------------------
run_case fresh ""
if [ "$(cat "$TMP/fresh/rc")" = 0 ]; then pass "fresh deploy succeeds"; else
  fail "fresh deploy failed: $(cat "$TMP/fresh/out.txt")"; fi
if [ -f "$TMP/fresh/served/index.html" ]; then pass "uploaded tarball carries index.html"; else
  fail "no index.html in the uploaded tarball"; fi
img="$(served_meta fresh 'property="og:image"')"
if printf '%s' "$img" | grep -q 'content="https://api.hq.work/api/public/apps/acme-summary/card.jpg"'; then
  pass "served page has og:image pointing at the hq-deploy card"
else
  fail "served page has no og:image card (got: ${img:-none})"
fi
for tag in 'property="og:title"' 'property="og:url"' 'name="twitter:card"' 'name="twitter:image"'; do
  if [ -n "$(served_meta fresh "$tag")" ]; then pass "served page has $tag"; else fail "served page missing $tag"; fi
done
if grep -q 'MODE=company' "$TMP/fresh/out.txt"; then pass "new company app is company-gated"; else
  fail "new company app was not company-gated"; fi

# --- case 2: redeploy of an app the owner made public ----------------------
run_case public public
if [ "$(cat "$TMP/public/rc")" = 0 ] && grep -q 'MODE=public' "$TMP/public/out.txt"; then
  pass "public app redeploys and stays public"
else
  fail "public app redeploy: $(cat "$TMP/public/out.txt")"
fi
if grep -Eq '^deploy (access app_1 |password-gate )' "$TMP/public/stub/calls.log"; then
  fail "redeploy changed the access mode of a public app"
else
  pass "redeploy left the public app's access mode alone"
fi
if [ -n "$(served_meta public 'property="og:image"')" ]; then pass "public redeploy serves og:image"; else
  fail "public redeploy has no og:image"; fi

# --- case 3: redeploy of a company-gated app keeps its gate ----------------
run_case gated company
if [ "$(cat "$TMP/gated/rc")" = 0 ] && grep -q 'MODE=company' "$TMP/gated/out.txt"; then
  pass "company-gated app redeploys behind the company gate"
else
  fail "gated redeploy: $(cat "$TMP/gated/out.txt")"
fi

# --- case 4: an hq-cli older than 5.345.311 stops before any deploy call ---
run_case old "" old
if [ "$(cat "$TMP/old/rc")" != 0 ] && grep -q "hq_cli_too_old" "$TMP/old/out.txt"; then
  pass "older hq-cli stops with hq_cli_too_old"
else
  fail "older hq-cli did not stop: rc=$(cat "$TMP/old/rc") $(cat "$TMP/old/out.txt")"
fi
if [ ! -e "$TMP/old/stub/uploaded.tgz" ] && ! grep -q "^deploy " "$TMP/old/stub/calls.log" 2>/dev/null; then
  pass "older hq-cli: no hq deploy call and nothing uploaded"
else
  fail "older hq-cli still called hq deploy or uploaded"
fi

if [ "$FAIL" = 0 ]; then echo "ALL PASS"; exit 0; else echo "FAILURES"; exit 1; fi
