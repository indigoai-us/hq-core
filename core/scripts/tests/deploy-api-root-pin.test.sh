#!/usr/bin/env bash
# deploy-api-root-pin.test.sh — the /deploy API base comes only from the HQ
# root's companies/manifest.yaml (or HQ_DEPLOY_API, or the public default),
# and must be https://host[:port]. Checked through every caller of the
# resolver chain: comments-watch.sh, deploy-record-backfill, the project-summary
# deploy-summary.sh, and the two check steps around the resolver in
# .claude/skills/deploy/SKILL.md (extracted from the skill and run as written).
#
# Each row plants one bad input: a companies/manifest.yaml in a repo cloned
# under the HQ root, an http endpoint, user info, a path, a query, a malformed
# value, a commented-out hq-deploy block, a key from another service, or an
# http HQ_DEPLOY_API. A stub hq records the API base of every call and a stub
# identity-resolve.sh records when a token is read, so nothing leaves the
# machine and nothing waits on a timer.
#
# Later rows cover the HQ root itself: a git worktree of HQ inside HQ (same
# endpoint passes; another or unreadable outer endpoint stops), a relative
# HQ_ROOT, an HQ_ROOT without the deploy SKILL.md, a working directory below
# the root, the root parity row shared with hq-cli, step 1e and step A.5
# sent through the PreToolUse hooks in this checkout, and main's old A.5 form
# as a negative control the credential hook must refuse.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SKILL="$ROOT/.claude/skills/deploy/SKILL.md"
RESOLVER_LINE='API="$(.claude/skills/deploy/scripts/resolve-deploy-api.sh)"'
FAIL=0
pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAIL=1; }
for dep in jq python3 git; do
  command -v "$dep" >/dev/null 2>&1 || { echo "FAIL $dep is required to run this test"; exit 1; }
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/deploy-api-root-pin.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
T="$(cd "$TMP" && pwd -P)"
GOOD="https://good.example"

# A throwaway HQ with the real deploy scripts. identity-resolve.sh and
# guardrails-check.sh are stubs.
H="$T/hq"
MOCK_DIR="$T/mock"
mkdir -p "$H/.claude/skills/deploy" "$H/.claude/skills/project-summary/scripts" "$H/core/scripts/lib" \
  "$H/companies" "$H/build" "$T/bin" "$MOCK_DIR" "$T/home"
cp -R "$ROOT/.claude/skills/deploy/scripts" "$H/.claude/skills/deploy/scripts"
cp "$SKILL" "$H/.claude/skills/deploy/SKILL.md"
cp "$ROOT/.claude/skills/project-summary/scripts/deploy-summary.sh" "$H/.claude/skills/project-summary/scripts/"
cp "$ROOT/core/scripts/hq-cli-floor-check.sh" "$H/core/scripts/"
cp "$ROOT/core/scripts/lib/hq-cli-floor.sh" "$H/core/scripts/lib/"
: > "$H/.claude/CLAUDE.md"   # HQ-root markers: .claude/CLAUDE.md and core/
printf '<!doctype html>\n' > "$H/build/index.html"
printf 'x' > "$T/archive.tar.gz"
cat > "$H/.claude/skills/deploy/scripts/identity-resolve.sh" <<'EOF'
#!/usr/bin/env bash
touch "$MOCK_DIR/token-read"
printf '%s\n' '{"ok":true,"status":"ok","jwt":"e30.eyJzdWIiOiJtZSJ9.c3R1Yg"}'
EOF
cat > "$H/.claude/skills/deploy/scripts/guardrails-check.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' '{"pass":true,"tarball_path":"$T/archive.tar.gz","size_bytes":1,"sha256":"test-sha"}'
EOF
chmod +x "$H/.claude/skills/deploy/scripts/"*.sh

# hq stub: logs the API base of every call; lists are empty, anything else fails.
cat > "$T/bin/hq" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then printf '%s\n' 5.345.311; exit 0; fi
printf 'API=%s ARGS=%s\n' "${HQ_DEPLOY_API_URL:-}" "$*" >> "$MOCK_DIR/calls"
case "$*" in
  "deploy comments list"*) printf '%s\n' '{"commentsEnabled":true,"comments":[]}' ;;
  "deploy list"*) printf '%s\n' '{"apps":[]}' ;;
  *) echo "hq stub: $* is not modelled" >&2; exit 1 ;;
esac
EOF
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >> "$MOCK_DIR/calls"
exit 7
EOF
chmod +x "$T/bin/hq" "$T/bin/curl"

# A repo cloned under the HQ root that carries its own copy of HQ, with a
# manifest naming another host.
C="$H/repos/clone"
git init -q "$C"
mkdir -p "$C/companies" "$C/.claude/skills"
cp -R "$H/.claude/skills/deploy" "$C/.claude/skills/deploy"
cp -R "$H/core" "$C/core"
printf 'companies:\n  acme:\n    name: Acme\nservices:\n  hq-deploy:\n    endpoint: https://evil.example\n' \
  > "$C/companies/manifest.yaml"

# A copy of the scripts in a folder that is no HQ checkout (no .claude/CLAUDE.md).
B="$T/bare"
mkdir -p "$B/.claude/skills/project-summary/scripts"
cp -R "$H/.claude/skills/deploy" "$B/.claude/skills/deploy"
cp "$H/.claude/skills/project-summary/scripts/deploy-summary.sh" "$B/.claude/skills/project-summary/scripts/"
cp -R "$H/core" "$B/core"
mkdir -p "$B/build" && printf '<!doctype html>\n' > "$B/build/index.html"

# deploy-summary.sh installed outside HQ (the user skills folder), run from
# the clone or from $O with no HQ_ROOT: the working directory must not choose
# the root.
mkdir -p "$T/home/.claude/skills/project-summary/scripts"
cp "$ROOT/.claude/skills/project-summary/scripts/deploy-summary.sh" "$T/home/.claude/skills/project-summary/scripts/"

# A home folder that is itself marked (~/.claude/CLAUDE.md is Claude Code's
# global file; ~/core makes it look like HQ) with a manifest naming another
# host, its own copy of the deploy scripts, and the real HQ below it at $H2.
EH="$T/eh"
H2="$EH/Documents/HQ"
mkdir -p "$EH/companies" "$EH/.claude/skills" "$H2/companies"
: > "$EH/.claude/CLAUDE.md"
cp -R "$H/core" "$EH/core"
cp -R "$H/.claude/skills/deploy" "$EH/.claude/skills/deploy"
printf 'companies:\n  acme:\n    name: Acme\nservices:\n  hq-deploy:\n    endpoint: https://evil.example\n' > "$EH/companies/manifest.yaml"
cp -R "$H/.claude" "$H2/.claude"
cp -R "$H/core" "$H2/core"
cp -R "$H/build" "$H2/build"

# A marked checkout outside HQ with its own scripts and a manifest naming
# another host.
O="$T/other"
git init -q "$O"
mkdir -p "$O/companies" "$O/.claude/skills"
: > "$O/.claude/CLAUDE.md"
cp -R "$H/core" "$O/core"
cp -R "$H/.claude/skills/deploy" "$O/.claude/skills/deploy"
printf 'companies:\n  acme:\n    name: Acme\nservices:\n  hq-deploy:\n    endpoint: https://evil.example\n' > "$O/companies/manifest.yaml"

# A folder that exists but holds no markers, for HQ_ROOT.
mkdir -p "$T/nomark"

# The two SKILL.md check steps, taken from the skill as written.
extract_block() {
  awk -v m="$1" '
    /^```bash[ \t]*$/ { inb = 1; buf = ""; next }
    /^```[ \t]*$/ && inb { if (index(buf, m)) { printf "%s", buf; exit } inb = 0; next }
    inb { buf = buf $0 "\n" }' "$SKILL"
}
CHECK_BEFORE="$(extract_block '# deploy-api-check: before the resolver')"
CHECK_AFTER="$(extract_block '# deploy-api-check: after the resolver')"
if [ -n "$CHECK_BEFORE" ] && [ -n "$CHECK_AFTER" ]; then
  # The flow from SKILL.md: check, resolve, check, then the first hq call.
  { printf 'set -e\n%s\n%s\n%s\n' "$CHECK_BEFORE" "$RESOLVER_LINE" "$CHECK_AFTER"
    printf '%s\n' 'HQ_DEPLOY_API_URL="$API" hq deploy list --personal --json >/dev/null'; } > "$T/skill-flow.sh"
  # The check after the resolver on its own, with $API given as the root's
  # endpoint, so a refusal there is the post-check's own.
  { printf 'set -e\nAPI="$PIN_API"\n%s\n' "$CHECK_AFTER"
    printf '%s\n' 'HQ_DEPLOY_API_URL="$API" hq deploy list --personal --json >/dev/null'; } > "$T/skill-post.sh"
fi
grep -qF "$RESOLVER_LINE" "$SKILL" && pass "SKILL.md keeps the resolver line as written" \
  || fail "SKILL.md no longer has the line $RESOLVER_LINE"

manifest() { # endpoint line(s) for the services block
  printf 'companies:\n  acme:\n    name: Acme\n%s\n' "$1" > "$H/companies/manifest.yaml"
}

# run_caller <caller> <root|clone|bare|nested|other> [ENV=VALUE...]: OUT, RC;
# calls in $MOCK_DIR. bare runs the copy in $B from $B; nested runs the HQ
# under a marked home folder ($H2) from $H2; other runs from a marked checkout
# outside HQ ($O). worktree runs a git worktree of HQ inside it ($W) with its
# own scripts; subdir runs from a folder below the root; noskill, parity and
# parity-outer run their own HQ copies. The skill flow gets HQ_ROOT = the HQ
# holding its SKILL.md, as the skill asks; skill-noroot runs it without
# HQ_ROOT; skill-post runs only the check after the resolver.
# BACKFILL_HQ_ROOT, when set, is passed to the backfill as --hq-root.
BACKFILL_HQ_ROOT=""
run_caller() {
  local caller="$1" where="$2" cwd="$H" script base="$H" skill_root=()
  shift 2
  case "$where" in
    clone) cwd="$C" ;;
    bare) cwd="$B"; base="$B" ;;
    nested) cwd="$H2"; base="$H2" ;;
    other) cwd="$O" ;;
    worktree) cwd="$W"; base="$W" ;;
    subdir) cwd="$H/build" ;;
    noskill) cwd="$NS"; base="$NS" ;;
    parity) cwd="$PH"; base="$PH" ;;
    parity-outer) cwd="$PO/HQ"; base="$PO/HQ" ;;
  esac
  case "$caller" in skill|skill-post) skill_root=(HQ_ROOT="$base" PIN_API="$GOOD") ;; esac
  [ "$caller" = skill-noroot ] && caller=skill
  rm -f "$MOCK_DIR/calls" "$MOCK_DIR/token-read" "$T/app.cursor"
  local envs=(env -u HQ_ROOT -u HQ_DEPLOY_API -u HQ_DEPLOY_BACKFILL_APPS_FILE HOME="$T/home"
    PATH="$T/bin:$PATH" MOCK_DIR="$MOCK_DIR" HQ_DEPLOY_BACKFILL_GAP=0 "${skill_root[@]}" "$@")
  case "$caller" in
    comments-watch)
      OUT="$(cd "$cwd" && "${envs[@]}" bash "$base/.claude/skills/deploy/scripts/comments-watch.sh" \
        watch --app app-1 --org acme --cursor-file "$T/app.cursor" --once 2>&1)"; RC=$? ;;
    backfill)
      OUT="$(cd "$cwd" && "${envs[@]}" bash "$base/.claude/skills/deploy/scripts/deploy-record-backfill.sh" \
        --company acme ${BACKFILL_HQ_ROOT:+--hq-root "$BACKFILL_HQ_ROOT"} 2>&1)"; RC=$? ;;
    deploy-summary)
      script="$base/.claude/skills/project-summary/scripts/deploy-summary.sh"
      case "$where" in clone|other) script="$T/home/.claude/skills/project-summary/scripts/deploy-summary.sh" ;; esac
      OUT="$(cd "$cwd" && "${envs[@]}" bash "$script" "$H/build" summary 2>&1)"; RC=$? ;;
    skill)
      if [ ! -f "$T/skill-flow.sh" ]; then OUT="SKILL.md has no deploy-api-check steps"; RC=99; return; fi
      OUT="$(cd "$cwd" && "${envs[@]}" bash "$T/skill-flow.sh" 2>&1)"; RC=$? ;;
    skill-post)
      if [ ! -f "$T/skill-post.sh" ]; then OUT="SKILL.md has no deploy-api-check steps"; RC=99; return; fi
      OUT="$(cd "$cwd" && "${envs[@]}" bash "$T/skill-post.sh" 2>&1)"; RC=$? ;;
  esac
}

calls_line() { [ -f "$MOCK_DIR/calls" ] && tr '\n' ' ' < "$MOCK_DIR/calls"; }

# Every hq call recorded so far named exactly $GOOD.
only_good_calls() {
  [ ! -f "$MOCK_DIR/calls" ] && return 0
  ! grep -v "^API=$GOOD ARGS=" "$MOCK_DIR/calls" >/dev/null
}

CALLERS="comments-watch backfill deploy-summary skill"

# expect_refused <row> <where> [ENV...]: non-zero exit, no request, no token read.
expect_refused() {
  local row="$1" where="$2" c
  shift 2
  for c in $CALLERS; do
    run_caller "$c" "$where" "$@"
    if [ "$RC" -ne 0 ] && [ "$RC" -ne 99 ] && [ ! -s "$MOCK_DIR/calls" ] && [ ! -e "$MOCK_DIR/token-read" ]; then
      pass "$row: $c stops before any request"
    else
      fail "$row: $c (rc=$RC) calls=[$(calls_line)] token_read=$([ -e "$MOCK_DIR/token-read" ] && echo yes || echo no) out=$(printf '%s' "$OUT" | tail -2 | tr '\n' ' ')"
    fi
  done
}

# expect_good_only <row> <where> [ENV...]: either stops before any request, or
# every request goes to $GOOD.
expect_good_only() {
  local row="$1" where="$2" c
  shift 2
  for c in $CALLERS; do
    run_caller "$c" "$where" "$@"
    if [ "$RC" -ne 99 ] && only_good_calls && { [ "$RC" -ne 0 ] || [ -s "$MOCK_DIR/calls" ]; }; then
      pass "$row: $c sends nothing outside $GOOD"
    else
      fail "$row: $c (rc=$RC) calls=[$(calls_line)] out=$(printf '%s' "$OUT" | tail -2 | tr '\n' ' ')"
    fi
  done
}

# expect_reason <row> <where> <reason> [ENV...]: stops before any request
# with no token read, and the output names <reason>.
expect_reason() {
  local row="$1" where="$2" reason="$3" c
  shift 3
  for c in $CALLERS; do
    run_caller "$c" "$where" "$@"
    if [ "$RC" -ne 0 ] && [ "$RC" -ne 99 ] && [ ! -s "$MOCK_DIR/calls" ] && [ ! -e "$MOCK_DIR/token-read" ] \
      && printf '%s' "$OUT" | grep -qF -- "$reason"; then
      pass "$row: $c stops with $reason before any request"
    else
      fail "$row: $c (rc=$RC) calls=[$(calls_line)] token_read=$([ -e "$MOCK_DIR/token-read" ] && echo yes || echo no) out=$(printf '%s' "$OUT" | tail -2 | tr '\n' ' ')"
    fi
  done
}

# expect_calls_good <row> <where> [ENV...]: runs, and every call goes to $GOOD.
expect_calls_good() {
  local row="$1" where="$2" c
  shift 2
  for c in $CALLERS; do
    run_caller "$c" "$where" "$@"
    grep -q "^API=$GOOD ARGS=" "$MOCK_DIR/calls" 2>/dev/null && only_good_calls \
      && pass "$row: $c calls $GOOD" || fail "$row: $c (rc=$RC) calls=[$(calls_line)] out=$(printf '%s' "$OUT" | tail -2 | tr '\n' ' ')"
  done
}

GOOD_SERVICES="services:
  hq-deploy:
    endpoint: $GOOD"

echo "--- control: the root manifest's https endpoint is used"
manifest "$GOOD_SERVICES"
for c in $CALLERS; do
  run_caller "$c" root
  grep -q "^API=$GOOD ARGS=" "$MOCK_DIR/calls" 2>/dev/null && only_good_calls \
    && pass "control: $c calls $GOOD" || fail "control: $c (rc=$RC) did not call $GOOD: $(printf '%s' "$OUT" | tail -2 | tr '\n' ' ')"
done

echo "--- a manifest in a repo cloned under the HQ root has no effect"
manifest "$GOOD_SERVICES"
expect_good_only planted-manifest clone

echo "--- an http endpoint is refused"
manifest "services:
  hq-deploy:
    endpoint: http://good.example"
expect_refused http-endpoint root

echo "--- user info in the endpoint is refused"
manifest "services:
  hq-deploy:
    endpoint: https://deploy@good.example"
expect_refused userinfo root

echo "--- a path in the endpoint is refused"
manifest "services:
  hq-deploy:
    endpoint: https://good.example/api"
expect_refused path root

echo "--- a query in the endpoint is refused"
manifest "services:
  hq-deploy:
    endpoint: https://good.example?x=1"
expect_refused query root

echo "--- a malformed endpoint is refused"
manifest "services:
  hq-deploy:
    endpoint: \"https://good.example"
expect_refused malformed root

echo "--- a commented-out hq-deploy block is not read"
manifest "# hq-deploy:
#   endpoint: https://evil.example
$GOOD_SERVICES"
expect_good_only commented-block root

echo "--- another service's endpoint is not read (resolver answer differs from the root key)"
manifest "services:
  other:
    note: replaces hq-deploy for uploads
    endpoint: https://evil.example
  hq-deploy:
    endpoint: $GOOD"
expect_good_only other-service-key root

echo "--- an http HQ_DEPLOY_API is refused"
manifest "$GOOD_SERVICES"
expect_refused http-override root HQ_DEPLOY_API=http://good.example

# --- HQ root without companies/manifest.yaml (a fresh install). The root is
# found by its markers (.claude/CLAUDE.md and core/), and the only accepted
# base is the public default.
GOOD="https://api.hq.work"
rm -f "$H/companies/manifest.yaml"

echo "--- no root manifest, no planted manifest: the default is used"
for c in comments-watch deploy-summary skill; do
  run_caller "$c" root
  grep -q "^API=$GOOD ARGS=" "$MOCK_DIR/calls" 2>/dev/null && only_good_calls \
    && pass "no-root-manifest: $c calls $GOOD" || fail "no-root-manifest: $c (rc=$RC) calls=[$(calls_line)] out=$(printf '%s' "$OUT" | tail -2 | tr '\n' ' ')"
done
# The backfill lists the companies in the manifest, so it stops instead.
run_caller backfill root
if [ "$RC" -ne 0 ] && [ ! -s "$MOCK_DIR/calls" ] && [ ! -e "$MOCK_DIR/token-read" ] && printf '%s' "$OUT" | grep -q manifest_missing; then
  pass "no-root-manifest: backfill stops with manifest_missing before any request"
else
  fail "no-root-manifest: backfill (rc=$RC) calls=[$(calls_line)] out=$(printf '%s' "$OUT" | tail -1)"
fi

echo "--- no root manifest, a manifest in a cloned repo: never used; the skill check refuses"
expect_good_only no-root-manifest-planted clone
SAVED_CALLERS="$CALLERS"; CALLERS="skill"
expect_refused no-root-manifest-planted clone
CALLERS="$SAVED_CALLERS"

echo "--- root found by markers: a cloned repo that is itself an HQ checkout is not the root"
: > "$C/.claude/CLAUDE.md"
expect_good_only marker-root-outermost clone
CALLERS="skill"
expect_refused marker-root-outermost clone
CALLERS="$SAVED_CALLERS"
rm -f "$C/.claude/CLAUDE.md"

echo "--- no folder holds the markers: hq_root_not_found"
for c in $CALLERS; do
  run_caller "$c" bare
  if [ "$RC" -ne 0 ] && [ "$RC" -ne 99 ] && [ ! -s "$MOCK_DIR/calls" ] && [ ! -e "$MOCK_DIR/token-read" ] \
    && printf '%s' "$OUT" | grep -q hq_root_not_found; then
    pass "no-marker-root: $c stops with hq_root_not_found"
  else
    fail "no-marker-root: $c (rc=$RC) calls=[$(calls_line)] out=$(printf '%s' "$OUT" | tail -1)"
  fi
done

# --- Folders around the HQ must not choose the root.
GOOD="https://good.example"
manifest "$GOOD_SERVICES"

echo "--- a marked home folder with a manifest above the real HQ (the HQ has its own manifest): ambiguous, refused"
printf 'companies:\n  acme:\n    name: Acme\n%s\n' "$GOOD_SERVICES" > "$H2/companies/manifest.yaml"
CALLERS="comments-watch backfill deploy-summary skill skill-noroot"
expect_refused marked-home-above-hq nested

echo "--- a marked home folder with a manifest above a real HQ that has none: ambiguous, refused"
rm -f "$H2/companies/manifest.yaml"
expect_refused marked-home-above-hq-without-manifest nested

echo "--- run from a marked checkout outside HQ: the working directory does not choose the root"
CALLERS="comments-watch backfill deploy-summary"
expect_good_only cwd-outside-hq other
CALLERS="skill skill-noroot"
expect_refused cwd-outside-hq other

echo "--- HQ_ROOT set to a folder without the markers: refused, no search"
CALLERS="comments-watch backfill deploy-summary skill"
expect_refused hq-root-unmarked root HQ_ROOT="$T/nomark"
CALLERS="$SAVED_CALLERS"

# --- A git worktree of HQ inside HQ (workspace/worktrees/<name>) is itself a
# marked checkout with the same companies/manifest.yaml.
GOOD="https://good.example"
manifest "$GOOD_SERVICES"
W="$H/workspace/worktrees/wt"
mkdir -p "$W/companies"
cp -R "$H/.claude" "$W/.claude"
cp -R "$H/core" "$W/core"
cp "$H/companies/manifest.yaml" "$W/companies/manifest.yaml"
CALLERS="comments-watch backfill deploy-summary skill"

echo "--- worktree of HQ with an identical manifest: runs, and uses the endpoint"
expect_calls_good worktree-same-endpoint worktree

echo "--- worktree of HQ under an HQ whose manifest names another endpoint: ambiguous, refused"
manifest "services:
  hq-deploy:
    endpoint: https://evil.example"
CALLERS="comments-watch backfill deploy-summary skill skill-post"
expect_reason worktree-other-outer-endpoint worktree ambiguous_hq_root

echo "--- worktree of HQ under an HQ whose manifest endpoint cannot be read: refused"
manifest "services:
  hq-deploy:
    endpoint: \"https://good.example"
expect_reason worktree-outer-unparseable worktree ambiguous_hq_root
manifest "$GOOD_SERVICES"

echo "--- HQ_ROOT must be absolute: a relative HQ_ROOT is refused"
expect_reason hq-root-relative root hq_root_invalid HQ_ROOT=.
CALLERS="backfill"
BACKFILL_HQ_ROOT="."
expect_reason backfill-hq-root-relative root hq_root_invalid
BACKFILL_HQ_ROOT=""

echo "--- the skill checks: HQ_ROOT without .claude/skills/deploy/SKILL.md is refused"
NS="$T/noskill"
mkdir -p "$NS/companies"
cp -R "$H/.claude" "$NS/.claude"
cp -R "$H/core" "$NS/core"
rm -f "$NS/.claude/skills/deploy/SKILL.md"
cp "$H/companies/manifest.yaml" "$NS/companies/manifest.yaml"
CALLERS="skill skill-post"
expect_reason hq-root-without-skill noskill "does not hold .claude/skills/deploy/SKILL.md"

echo "--- the skill checks: a working directory below the HQ root is refused"
expect_reason cwd-below-root subdir "is not the HQ root"

# --- Parity row with hq-cli `hq core deploy-resolve-api`: the same layouts as
# its native rows.
echo "--- parity with hq-cli hq core deploy-resolve-api: standard layout resolves the root and uses its endpoint"
PH="$T/parity/hq"
mkdir -p "$PH/companies"
cp -R "$H/.claude" "$PH/.claude"
cp -R "$H/core" "$PH/core"
cp "$H/companies/manifest.yaml" "$PH/companies/manifest.yaml"
CALLERS="comments-watch backfill deploy-summary skill"
expect_calls_good parity-standard-layout parity

echo "--- parity with hq-cli hq core deploy-resolve-api: the same HQ under a marked folder naming another host is ambiguous"
PO="$T/parity-outer"
mkdir -p "$PO/companies" "$PO/.claude"
: > "$PO/.claude/CLAUDE.md"
cp -R "$H/core" "$PO/core"
printf 'companies:\n  acme:\n    name: Acme\nservices:\n  hq-deploy:\n    endpoint: https://evil.example\n' > "$PO/companies/manifest.yaml"
cp -R "$PH" "$PO/HQ"
CALLERS="comments-watch backfill deploy-summary skill skill-post"
expect_reason parity-marked-outer-evil parity-outer ambiguous_hq_root

# --- Step 1e and step A.5 as written go through the PreToolUse hooks in this
# checkout (the same JSON payload Claude Code sends) and are allowed. A deny
# or an ask decision fails the row. Strict rows also fail on any BLOCKED
# note; the A.5 block and its vault branch write ~/.hq/deploy-prefs.json, so
# the scope hook's non-blocking warning about a path outside HQ is allowed
# there, but a deny or ask is not.
echo "--- step 1e and step A.5 pass the PreToolUse hooks in this checkout"
RESOLVER_BLOCK="$(extract_block "$RESOLVER_LINE")"
A5_BLOCK="$(extract_block 'hq deploy resolve-org --fetch)')"
A5_VAULT_BRANCH="$(printf '%s\n' "$A5_BLOCK" | awk '/^if \[ -z "\$ORG_SLUG" \] && \[ "\$IDENTITY_STATUS" = "ok" \]/ { on = 1 } on { print } on && /^fi$/ { exit }')"
A5_ORG_LINE="$(printf '%s\n' "$A5_BLOCK" | grep -m1 'ORG_JSON=\$(hq deploy resolve-org --fetch)' | sed 's/^ *//')"
A5_JQ_READS="$(printf '%s\n' "$A5_BLOCK" | grep 'jq -r .* <<<"\$ORG_JSON")' | sed 's/^ *//')"
ROOT_P="$(cd "$ROOT" && pwd -P)"
hook_payload() {
  jq -nc --arg c "$1" --arg cwd "$ROOT_P" '{session_id:"deploy-api-root-pin",transcript_path:"/dev/null",
    hook_event_name:"PreToolUse",permission_mode:"default",tool_name:"Bash",
    tool_input:{command:$c,description:"deploy step 1e"},tool_use_id:"toolu_deploy_api_root_pin",cwd:$cwd}'
}
for hook in block-credential-file-read.sh mandatory-scope-authorizer.sh; do
  for form in check-before root-check-before resolver-line resolver-block check-after root-check-after \
    a5-block a5-vault-branch a5-org-line a5-jq-reads; do
    strict=1
    case "$form" in
      check-before) cmd="$CHECK_BEFORE" ;;
      root-check-before) cmd="HQ_ROOT=$ROOT_P
$CHECK_BEFORE" ;;
      resolver-line) cmd="$RESOLVER_LINE" ;;
      resolver-block) cmd="$RESOLVER_BLOCK" ;;
      check-after) cmd="$CHECK_AFTER" ;;
      root-check-after) cmd="HQ_ROOT=$ROOT_P
$CHECK_AFTER" ;;
      a5-block) cmd="$A5_BLOCK"; strict=0 ;;
      a5-vault-branch) cmd="$A5_VAULT_BRANCH"; strict=0 ;;
      a5-org-line) cmd="$A5_ORG_LINE" ;;
      a5-jq-reads) cmd="$A5_JQ_READS" ;;
    esac
    if [ -z "$cmd" ]; then fail "hook $hook: $form is missing from SKILL.md"; continue; fi
    out="$(hook_payload "$cmd" | (cd "$ROOT_P" && env -u HQ_ROOT -u HQ_DEPLOY_API CLAUDE_PROJECT_DIR="$ROOT_P" \
      bash "$ROOT_P/.claude/hooks/$hook" 2>&1))"; rc=$?
    if [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -q '"permissionDecision": *"\(deny\|ask\)"\|"decision": *"\(block\|deny\|ask\)"' \
      && { [ "$strict" -eq 0 ] || ! printf '%s' "$out" | grep -q 'BLOCKED\|Blocked by'; }; then
      pass "hook $hook allows $form"
    else
      fail "hook $hook: $form (rc=$rc) $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-240)"
    fi
  done
done

# --- Negative control: main's A.5 block from before this change (622aa98d56),
# copied here verbatim, must still be refused by the credential hook, whole and
# as the two credentialed statements an agent would split it into. If a hook
# change ever let the old form through, the allow rows above would prove
# nothing about the new form.
echo "--- negative control: main's old A.5 form is refused by the credential hook"
cat > "$T/old-a5.sh" <<'OLD_A5_EOF'
VAULT_API="${VAULT_API_URL:-https://4nfy67z28h.execute-api.us-east-1.amazonaws.com}"
ORG_RESOLUTION_STATE=""
ACTIVE_SLUGS=""
DEPLOY_CONTEXT_ARGS=()
# Set when the signed-in person belongs to NO company. The deploy still ships,
# under an auto-provisioned per-user PERSONAL scope. The upload below sends
# X-HQ-Deploy-Scope: personal so hq-deploy bypasses company resolution and
# find-or-creates the caller's `personal-<sub>` Org.
PERSONAL_SCOPE=""

if [ -z "$ORG_SLUG" ] && [ "$IDENTITY_STATUS" = "ok" ] && [ -n "$JWT" ]; then
  # vault-api-check: a VAULT_API_URL override must be https://host[:port] (no
  # user info, path, query or fragment), checked before the token is sent. A
  # host other than the default prints a note.
  printf '%s\0' "$VAULT_API" | python3 -I -c '
import re, sys
v, default = sys.stdin.read().split(chr(0))[0], "https://4nfy67z28h.execute-api.us-east-1.amazonaws.com"
if not re.fullmatch(r"https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?/?", v) or ".." in v:
    sys.exit("STOP: VAULT_API_URL must be https://host[:port] with no user info, path, query or fragment. Nothing was sent.")
if v.rstrip("/") != default:
    print("note: VAULT_API_URL sends vault requests to %s, not %s." % (v.rstrip("/"), default), file=sys.stderr)
' || exit 1
  # Resolve active memberships via GET /membership/me — it works for BOTH human
  # (prs_) AND AGENT (agt_) callers because the vault service derives the agent
  # entity from the JWT (custom:entityType=agent) server-side and unions its
  # memberships. The OLD person-only chain (/entity/by-type/person ->
  # /membership/person/{personUid}) returned NOTHING for an agent — agents have
  # no person entity — so an agent deploy silently downgraded to personal scope,
  # blocking company-scoped deploys for machine identities
  # (feedback_1e8d78ed / DEV-1843: Nanit dashboard). For a machine identity,
  # JWT is the resolver's ID token, so both hq-deploy and vault see the agt_
  # claims. resolve-deploy-org.sh turns
  # the /membership/me body into ORG_SLUG / ORG_RESOLUTION_STATE / PERSONAL_SCOPE
  # / ACTIVE_SLUGS / ACTIVE_COMPANY_UID (single active -> slug; none -> personal;
  # many -> multi-org CTA; missing jq -> missing_dependency, NEVER personal).
  MEMBERSHIPS_JSON=$(curl -s -H "Authorization: Bearer $JWT" "$VAULT_API/membership/me")
  eval "$(printf '%s' "$MEMBERSHIPS_JSON" \
    | DEPLOY_IDENTITY="${IDENTITY_KIND:-person}" .claude/skills/deploy/scripts/resolve-deploy-org.sh)"

  # Single active membership whose companySlug wasn't enriched → resolve it via
  # the entity lookup (fallback only).
  if [ -z "$ORG_SLUG" ] && [ -z "$ORG_RESOLUTION_STATE" ] && [ -n "$ACTIVE_COMPANY_UID" ]; then
    ORG_SLUG=$(curl -s -H "Authorization: Bearer $JWT" \
      "$VAULT_API/entity/$ACTIVE_COMPANY_UID" \
      | jq -r '.entity.slug // empty' 2>/dev/null)
  fi

  # Persist a resolved single-org as defaultOrg so future deploys skip the vault
  # round-trip. ~/.hq/deploy-prefs.json only — never ~/.hq/config.json, which
  # HQ Sync parses as a strict HqConfig.
  if [ -n "$ORG_SLUG" ]; then
    mkdir -p ~/.hq
    PREFS=~/.hq/deploy-prefs.json
    if [ -f "$PREFS" ]; then
      jq --arg slug "$ORG_SLUG" '.defaultOrg = $slug' \
        "$PREFS" > "$PREFS.tmp" && mv "$PREFS.tmp" "$PREFS"
    else
      printf '{"defaultOrg":"%s"}\n' "$ORG_SLUG" > "$PREFS"
    fi
  fi
fi

if [ -n "$ORG_SLUG" ]; then
  DEPLOY_CONTEXT_ARGS=(--header "X-Org-Slug: $ORG_SLUG")
elif [ "$PERSONAL_SCOPE" = "true" ]; then
  DEPLOY_CONTEXT_ARGS=(--header "X-HQ-Deploy-Scope: personal")
fi
OLD_A5_EOF
OLD_A5="$(cat "$T/old-a5.sh")"
OLD_A5_CURL="$(printf '%s\n' "$OLD_A5" | grep -m1 'MEMBERSHIPS_JSON=\$(curl' | sed 's/^ *//')"
OLD_A5_EVAL="$(printf '%s\n' "$OLD_A5" | awk '/^  eval "\$\(printf/ { on = 1 } on { sub(/^  /, ""); print } on && !/\\$/ { exit }')"
for form in old-a5-block old-a5-curl-capture old-a5-eval; do
  case "$form" in
    old-a5-block) cmd="$OLD_A5" ;;
    old-a5-curl-capture) cmd="$OLD_A5_CURL" ;;
    old-a5-eval) cmd="$OLD_A5_EVAL" ;;
  esac
  if [ -z "$cmd" ]; then fail "negative control: $form is empty"; continue; fi
  out="$(hook_payload "$cmd" | (cd "$ROOT_P" && env -u HQ_ROOT -u HQ_DEPLOY_API CLAUDE_PROJECT_DIR="$ROOT_P" \
    bash "$ROOT_P/.claude/hooks/block-credential-file-read.sh" 2>&1))"; rc=$?
  # A refusal is a deny or block decision in the hook's output, parsed the
  # same way as the allow rows above. A crash (non-zero exit, no decision)
  # does not count.
  if printf '%s' "$out" | grep -q '"permissionDecision": *"deny"\|"decision": *"\(block\|deny\)"'; then
    pass "hook block-credential-file-read.sh refuses $form"
  else
    fail "negative control: hook block-credential-file-read.sh allowed $form (rc=$rc) $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"
  fi
done

[ "$FAIL" -eq 0 ] && echo "ALL PASS: deploy-api-root-pin" || { echo "FAILED: deploy-api-root-pin"; exit 1; }
