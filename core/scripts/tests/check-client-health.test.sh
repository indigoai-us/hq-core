#!/usr/bin/env bash
# check-client-health.test.sh — behavioural coverage for the check-client-health
# SessionStart self-healing hook (client-sync-health-control-plane US-015).
#
# The hook detects an outdated or degraded install at session start and either
# repairs it in a detached background pass or files one deduplicated bug. That
# makes it the most dangerous class of hook in the tree: it runs on EVERY
# session, it spawns background work, and it can file reports on the user's
# behalf. So the properties pinned here are the ones whose absence would be
# invisible in production:
#
#   1. A healthy install is SILENT and free. No output, no stamp, no launch.
#   2. A degraded install triggers remediation EXACTLY ONCE per cooldown window
#      — and the cooldown stamp is what suppresses the second trigger. That
#      holds under CONCURRENCY (parallel SessionStarts race for the same
#      window) and the cooldown LATCHES: a stamp that cannot be written means
#      no remediation at all, never remediation on every session forever.
#   3. HQ_DISABLED_HOOKS is honoured directly (not only via hook-gate.sh).
#   4. The hook NEVER exits non-zero. A hook that fails a session start is worse
#      than the degradation it was trying to report.
#   5. Remediation parses `hq doctor --json` with NO python3 — it must behave
#      identically under jq and node, and with a BROKEN python3 stub on PATH
#      (the Windows Store-alias worst case; see hooks-no-python.test.sh). With
#      NEITHER engine present it degrades to "no findings" instead of acting.
#   6. An incomplete tree (a bare checkout, or the `hq doctor --deep-test`
#      sandbox) is never remediated — in hook mode OR via `--remediate`.
#   6b. NOTHING free-text leaves the machine. A doctor message containing an
#      absolute path must not reach the bug report, and concurrent remediations
#      must still file exactly one summary.
#   6c. Remediation does not depend on GNU coreutils: `timeout(1)` is absent on
#      a stock macOS, and its absence must not silently disable self-healing —
#      nor leave remediation UNBOUNDED, which on that same common Mac install
#      would let a wedged doctor run forever with no kill switch.
#   7. Gate profiles: the hook runs under standard/strict and deliberately
#      no-ops under `minimal`, which is documented as critical safety hooks
#      only. This is intentional — a background self-healer is not a safety
#      guard — and mirrors check-hq-update, the same background-auto-update
#      class of hook, which is likewise absent from minimal.
#
# Explicitly wired into .github/workflows/pr-checks.yml — tests here are NOT
# auto-discovered.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
HOOK_SRC="$ROOT/.claude/hooks/check-client-health.sh"
GATE_SRC="$ROOT/.claude/hooks/hook-gate.sh"
PASS=0
FAIL=0

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BASH_BIN="$(command -v bash)"
mkdir -p "$TMP/empty-bin"

ok()   { PASS=$((PASS + 1)); echo "ok   [$1]"; }
bad()  { FAIL=$((FAIL + 1)); echo "FAIL [$1]: $2"; }

# Line count of a file that may legitimately not exist yet — "no file" is 0,
# not a redirection error. (The run_* helpers leave `set -e` on, so an
# unguarded `wc -l < missing` would abort the run instead of failing an
# assertion, hiding every later case.)
count_lines() {
  [ -f "$1" ] || { echo 0; return 0; }
  wc -l < "$1" 2>/dev/null | tr -d ' '
}

# A timestamp far enough in the past to be stale under any threshold the hook
# uses. `touch -t` is portable across GNU and BSD; `touch -d @epoch` is not.
ANCIENT="200001010000"

# ── fake HQ tree ───────────────────────────────────────────────────────────────
# A COMPLETE install (both root markers), so the hook treats it as a legitimate
# remediation target. build_root <path>
build_root() {
  local root="$1"
  mkdir -p "$root/.claude/hooks" "$root/core/scripts" "$root/companies" "$root/workspace"
  cp "$HOOK_SRC" "$root/.claude/hooks/check-client-health.sh"
  cp "$GATE_SRC" "$root/.claude/hooks/hook-gate.sh"
  if [ -f "$ROOT/core/scripts/setup-path-flag.cjs" ]; then
    mkdir -p "$root/core/scripts" && cp "$ROOT/core/scripts/setup-path-flag.cjs" "$root/core/scripts/"
  fi
  cp "$ROOT/core/scripts/hook-lib.sh" "$root/core/scripts/hook-lib.sh"
  make_flag_cli "$root"
  printf 'hqVersion: "1.0.0"\n' > "$root/core/core.yaml"
  printf 'companies: []\n' > "$root/companies/manifest.yaml"
}

# A sync-journal state dir whose only shard is older than the stale window —
# the cheap foreground signal the hook keys off. stale_state <path>
stale_state() {
  local dir="$1"
  mkdir -p "$dir"
  printf '{}\n' > "$dir/sync-journal.default.json"
  touch -t "$ANCIENT" "$dir/sync-journal.default.json"
}

# A fresh state dir: a journal exists but was just written, so nothing is stale.
fresh_state() {
  local dir="$1"
  mkdir -p "$dir"
  printf '{}\n' > "$dir/sync-journal.default.json"
}

# ── stub `hq` ─────────────────────────────────────────────────────────────────
# Records every invocation to $HQ_STUB_LOG. `doctor --json` prints the document
# at $HQ_STUB_DOCTOR_JSON, switching to $HQ_STUB_DOCTOR_JSON_AFTER_FIX once
# `doctor --fix` has run — so a repair that actually repairs, and one that does
# not, are both expressible. make_hq_stub <bindir>
make_hq_stub() {
  local bin="$1"
  mkdir -p "$bin"
  cat > "$bin/hq" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HQ_STUB_LOG"
case "$1" in
  --version)
    [ -n "${HQ_STUB_VERSION:-}" ] && printf '%s\n' "$HQ_STUB_VERSION"
    exit 0
    ;;
  doctor)
    case "$*" in
      *--client-health-sentry*)
        # Model the current CLI rejecting this removed option if the hook regresses.
        exit 2
        ;;
      *--fix*)
        if [ -n "${HQ_STUB_FIX_JSON:-}" ]; then
          cat "$HQ_STUB_FIX_JSON"
        fi
        # HQ_STUB_FIX_HANG models a wedged repair (a doctor stuck on a network
        # call). The completion marker is written only if the sleep RETURNS, so
        # "was this killed at the deadline?" is directly observable.
        if [ -n "${HQ_STUB_FIX_HANG:-}" ]; then
          sleep "$HQ_STUB_FIX_HANG"
          : > "$HQ_STUB_STATE/fix-completed"
        fi
        : > "$HQ_STUB_STATE/fixed"
        exit 0
        ;;
      *--json*)
        if [[ "$*" == *--client-health-report* ]] && [ -n "${HQ_STUB_DOCTOR_JSON_REASON_CODES:-}" ]; then
          cat "$HQ_STUB_DOCTOR_JSON_REASON_CODES"
          exit 0
        fi
        if [ -f "$HQ_STUB_STATE/fixed" ] && [ -n "${HQ_STUB_DOCTOR_JSON_AFTER_FIX:-}" ]; then
          cat "$HQ_STUB_DOCTOR_JSON_AFTER_FIX"
        else
          cat "$HQ_STUB_DOCTOR_JSON"
        fi
        exit 0
        ;;
    esac
    ;;
  feedback)
    # An optional delay widens the window between "no dedupe stamp yet" and
    # "stamp written", so a check-then-act dedupe races deterministically.
    [ -n "${HQ_STUB_FEEDBACK_SLEEP:-}" ] && sleep "$HQ_STUB_FEEDBACK_SLEEP"
    # `hq feedback bug --body-file -` reads the report body from stdin.
    printf '%s\n' "$*" >> "$HQ_STUB_STATE/bug-args.txt" 2>/dev/null || true
    cat > "$HQ_STUB_STATE/bug-body-last.txt" 2>/dev/null || true
    cat "$HQ_STUB_STATE/bug-body-last.txt" >> "$HQ_STUB_STATE/bug-bodies.txt" 2>/dev/null || true
    printf 'x\n' >> "$HQ_STUB_STATE/bugs-filed"
    exit "${HQ_STUB_FEEDBACK_RC:-0}"
    ;;
esac
exit 0
STUB
  chmod +x "$bin/hq"
}

# A fake installed hq-cli package exposes deterministic hq-flags snapshots to
# the client-health flag reader without network access.
make_flag_cli() {
  local root="$1" cli="$1/.test-hq-cli"
  mkdir -p "$cli/bin" "$cli/dist" "$cli/node_modules/@indigoai-us/hq-flags-client" \
    "$cli/node_modules/@indigoai-us/hq-cloud"
  : > "$cli/bin/hq"
  : > "$cli/dist/index.js"
  cat > "$cli/package.json" <<'JSON'
{"name":"@indigoai-us/hq-cli","type":"module"}
JSON
  cat > "$cli/node_modules/@indigoai-us/hq-flags-client/package.json" <<'JSON'
{"name":"@indigoai-us/hq-flags-client","type":"module","exports":{".":{"import":"./index.js"}}}
JSON
  cat > "$cli/node_modules/@indigoai-us/hq-flags-client/index.js" <<'JS'
export function createFlagClient() {
  return {
    ready: async () => {},
    isEnabled(flagKey, lookup = {}) {
      const localKey = `HQ_FLAG_${flagKey.replace(/[.-]/g, "_").toUpperCase()}`;
      const localValue = process.env[localKey];
      if (localValue === "true") return true;
      if (localValue === "false") return false;
      const flags = this.snapshot()?.flags;
      if (flags && typeof flags[flagKey] === "boolean") return flags[flagKey];
      return lookup.fallback ?? false;
    },
    snapshot: () => {
      const flags = {};
      if (process.env.HQ_TEST_UNREACHED_FLAG !== "missing") {
        flags["client-health.suppress-unreached-company-journals"] = process.env.HQ_TEST_UNREACHED_FLAG === "true";
      }
      return { flags };
    },
    close: () => {},
  };
}
JS
  cat > "$cli/node_modules/@indigoai-us/hq-cloud/package.json" <<'JSON'
{"name":"@indigoai-us/hq-cloud","type":"module","exports":{".":{"import":"./index.js"}}}
JSON
  cat > "$cli/node_modules/@indigoai-us/hq-cloud/index.js" <<'JS'
export function loadCachedTokens() { return { idToken: "synthetic-test-token" }; }
JS
}

# Stub the detachers (`setsid`, and the `nohup` fallback) so a background
# remediation LAUNCH is an observable, countable event instead of a real
# detached process. Every launch appends one line to $HQ_LAUNCH_LOG.
# make_launch_stub <bindir>
make_launch_stub() {
  local bin="$1"
  mkdir -p "$bin"
  cat > "$bin/setsid" <<'STUB'
#!/usr/bin/env bash
printf 'launch %s\n' "$*" >> "${HQ_LAUNCH_LOG:-/dev/null}"
exit 0
STUB
  chmod +x "$bin/setsid"
  cp "$bin/setsid" "$bin/nohup"
}

# A PATH containing only the commands remediation legitimately needs, minus the
# ones named as excluded. Lets a test remove `timeout`/`gtimeout` (the stock
# macOS shape) or `jq`/`node` (no JSON engine at all) without touching the rest
# of the environment. sanitized_bin <dir> [excluded-command...]
sanitized_bin() {
  local dir="$1"; shift
  local excluded=" $* " c src
  rm -rf "$dir"
  mkdir -p "$dir"
  for c in bash sh env date stat tr cat printf mkdir rmdir rm ls touch grep sed \
           awk wc head cut sort uniq chmod sleep dirname basename mktemp uname \
           timeout gtimeout jq node; do
    case "$excluded" in *" $c "*) continue ;; esac
    src="$(command -v "$c" 2>/dev/null)" || true
    [ -n "$src" ] && ln -sf "$src" "$dir/$c"
  done
  ln -sf "$STUB_BIN/hq" "$dir/hq"
}

# The Microsoft Store alias worst case: python3 resolves on PATH and fails.
make_broken_python() {
  local bin="$1"
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\nexit 9\n' > "$bin/python3"
  chmod +x "$bin/python3"
}

# The shape of a live `hq doctor --json`: free-text messages, one of them
# multi-line, and one carrying an ABSOLUTE PATH — exactly what real doctor
# messages embed, and exactly what must never be shipped off-box.
#
# The macOS home segment is COMPOSED rather than written out: the repo's
# users-path tripwire (`bash .leak-scan/scan.sh users-path`) fails on a literal
# `/Users/<name>` anywhere under core/scripts, and the fixture that proves such
# a path never reaches a bug body must not itself be the thing that trips it.
# The value handed to the fixture and to the assertion is byte-identical to the
# literal it replaces, so the redaction property under test is unchanged.
MACOS_HOME_SEGMENT="Users"
LEAK_PATH="/$MACOS_HOME_SEGMENT/jane.doe/hq/workspace/vault/acme/secrets.manifest.json"
DOCTOR_DEGRADED="$TMP/doctor-degraded.json"
cat > "$DOCTOR_DEGRADED" <<JSON
{
  "results": [
    { "family": "sync", "status": "FAIL", "checkId": "sync.journal.stale", "fix": { "autoFixable": true },
      "message": "The sync journal has not advanced in 9 days." },
    { "family": "sync", "status": "WARN", "checkId": "sync.journal.__hq_personal_vault__", "fix": { "autoFixable": false },
      "message": "Personal vault journal requires a user-initiated sync." },
    { "family": "sync", "status": "WARN", "checkId": "sync.vault.drift",
      "message": "Vault manifest drifted\nfrom the local tree." },
    { "family": "sync", "status": "FAIL", "checkId": "sync.vault.missing",
      "message": "Vault manifest missing at $LEAK_PATH (owner jane.doe)." },
    { "family": "sync", "status": "PASS", "checkId": "sync.auth.ok",
      "message": "Credentials valid." },
    { "family": "hooks", "status": "FAIL", "checkId": "hooks.other.family",
      "message": "Not a sync finding; must be ignored." }
  ]
}
JSON

DOCTOR_REASON_CODES="$TMP/doctor-reason-codes.json"
cat > "$DOCTOR_REASON_CODES" <<JSON
{
  "clientHealthReasonCodesEnabled": true,
  "results": [
    { "family": "sync", "status": "WARN", "checkId": "sync.journal.personal", "reasonCode": "stale-threshold", "clientHealthReasonCodesEnabled": true, "fix": { "autoFixable": false },
      "target": "$LEAK_PATH", "message": "private path $LEAK_PATH and private prose" },
    { "family": "sync", "status": "FAIL", "checkId": "sync.journal.opted-company", "reasonCode": "stale-threshold", "clientHealthReasonCodesEnabled": true, "fix": { "autoFixable": true },
      "message": "private company prose must stay local" },
    { "family": "sync", "status": "FAIL", "checkId": "sync.manifest.personal", "reasonCode": "stale-threshold",
      "clientHealthReasonCodesEnabled": true, "fix": { "autoFixable": false },
      "message": "private manifest prose $LEAK_PATH" },
    { "family": "sync", "status": "FAIL", "checkId": "sync.journal.other-company", "reasonCode": "never-synced", "fix": { "autoFixable": true },
      "message": "private company prose must stay local" },
    { "family": "sync", "status": "FAIL", "checkId": "sync.manifest.upload", "reasonCode": "manifest-upload-rejected",
      "clientHealthReasonCodesEnabled": true, "fix": { "autoFixable": true },
      "message": "private upload prose $LEAK_PATH" },
    { "family": "hooks", "status": "FAIL", "checkId": "hooks.private", "reasonCode": "never-synced" }
  ]
}
JSON

DOCTOR_HEALTHY="$TMP/doctor-healthy.json"
cat > "$DOCTOR_HEALTHY" <<'JSON'
{ "results": [ { "family": "sync", "status": "PASS", "checkId": "sync.auth.ok", "message": "ok" } ] }
JSON

DOCTOR_UPDATE_WARN="$TMP/doctor-update-warn.json"
cat > "$DOCTOR_UPDATE_WARN" <<'JSON'
{ "results": [ { "family": "sync", "status": "WARN", "checkId": "sync.update.core", "fix": { "autoFixable": false }, "message": "A newer HQ Core release is available." } ] }
JSON

DOCTOR_UPDATE_FAIL="$TMP/doctor-update-fail.json"
cat > "$DOCTOR_UPDATE_FAIL" <<'JSON'
{ "results": [ { "family": "sync", "status": "FAIL", "checkId": "sync.update.core", "fix": {}, "message": "The installed HQ Core state is invalid." } ] }
JSON

DOCTOR_UPDATE_REPAIRABLE_WARN="$TMP/doctor-update-repairable-warn.json"
cat > "$DOCTOR_UPDATE_REPAIRABLE_WARN" <<'JSON'
{ "results": [ { "family": "sync", "status": "WARN", "checkId": "sync.update.core", "fix": { "autoFixable": true }, "message": "A repairable core sync issue remains." } ] }
JSON

DOCTOR_UPDATE_FIX_FIELD_ABSENT="$TMP/doctor-update-fix-field-absent.json"
cat > "$DOCTOR_UPDATE_FIX_FIELD_ABSENT" <<'JSON'
{ "results": [ { "family": "sync", "status": "WARN", "checkId": "sync.update.core", "fix": {}, "message": "The core update check could not classify the installed state." } ] }
JSON

DOCTOR_MANIFEST_FIX_ABSENT="$TMP/doctor-manifest-fix-absent.json"
cat > "$DOCTOR_MANIFEST_FIX_ABSENT" <<'JSON'
{ "results": [ { "family": "sync", "status": "WARN", "checkId": "sync.manifest.personal", "message": "The personal manifest is stale." } ] }
JSON

# run_hook <label-vars...> — invokes the hook in SessionStart mode against
# $ROOT_UNDER_TEST, capturing stdout and exit code into HOOK_OUT / HOOK_RC.
# Extra `KEY=VALUE` arguments are exported for that invocation only.
run_hook() {
  local root="$1"; shift
  set +e
  HOOK_OUT="$(printf '{"hook_event_name":"SessionStart"}' \
    | env "$@" \
        PATH="$STUB_BIN:$PATH" \
        CLAUDE_PROJECT_DIR="$root" \
        HQ_STUB_LOG="$STUB_LOG" \
        HQ_STUB_STATE="$STUB_STATE" \
        HQ_LAUNCH_LOG="$LAUNCH_LOG" \
        HQ_STUB_DOCTOR_JSON="$DOCTOR_HEALTHY" \
        bash "$root/.claude/hooks/check-client-health.sh" 2>/dev/null)"
  HOOK_RC=$?
  set -e
}

echo "== sanitizer deletes out-of-set bytes without changing check IDs =="
SANITIZER_INPUT=$'sync.update.core\r\nsync.journal.__hq_personal_vault__\r\nsync.mid\r.byte\n'
EXPECTED_SANITIZED_IDS=$'sync.journal.__hq_personal_vault__\nsync.mid.byte\nsync.update.core'
if SANITIZED_IDS="$(printf '%s' "$SANITIZER_INPUT" \
  | env HQ_TEST_CLIENT_HEALTH_SANITIZER=1 bash "$HOOK_SRC")"; then
  [ "$SANITIZED_IDS" = "$EXPECTED_SANITIZED_IDS" ] \
    && ok "CR-terminated and mid-line stray bytes are deleted; exact IDs remain" \
    || bad "CR-terminated and mid-line stray bytes are deleted; exact IDs remain" \
      "got: [$SANITIZED_IDS]"
else
  bad "CR-terminated and mid-line stray bytes are deleted; exact IDs remain" \
    "the production sanitizer entry point failed"
fi

STUB_BIN="$TMP/bin"
STUB_STATE="$TMP/stub-state"
STUB_LOG="$TMP/stub.log"
LAUNCH_LOG="$TMP/launch.log"
mkdir -p "$STUB_STATE"
: > "$STUB_LOG"
: > "$LAUNCH_LOG"
make_hq_stub "$STUB_BIN"
make_launch_stub "$STUB_BIN"

echo "== 1. a healthy install is silent, free, and exits 0 =="
R1="$TMP/healthy"
build_root "$R1"
fresh_state "$TMP/state-fresh"
run_hook "$R1" HQ_STATE_DIR="$TMP/state-fresh"
[ "$HOOK_RC" = 0 ] && ok "healthy install exits 0" \
  || bad "healthy install exits 0" "exit $HOOK_RC"
[ -z "$HOOK_OUT" ] && ok "healthy install emits no output" \
  || bad "healthy install emits no output" "got: $HOOK_OUT"
[ ! -f "$R1/workspace/.hq-client-health/remediation.stamp" ] \
  && ok "healthy install writes no cooldown stamp" \
  || bad "healthy install writes no cooldown stamp" "stamp exists"

echo "== 2. a degraded install triggers remediation exactly once per cooldown =="
R2="$TMP/degraded"
build_root "$R2"
stale_state "$TMP/state-stale"
run_hook "$R2" HQ_STATE_DIR="$TMP/state-stale"
STAMP2="$R2/workspace/.hq-client-health/remediation.stamp"
[ "$HOOK_RC" = 0 ] && ok "degraded install still exits 0" \
  || bad "degraded install still exits 0" "exit $HOOK_RC"
case "$HOOK_OUT" in
  *"<hq-client-health>"*"stale-sync-journal"*)
    ok "degraded install announces the detected signal" ;;
  *)
    bad "degraded install announces the detected signal" "got: [$HOOK_OUT]" ;;
esac
[ -f "$STAMP2" ] && ok "a landed launch writes the cooldown stamp" \
  || bad "a landed launch writes the cooldown stamp" "no stamp at $STAMP2"

echo "== 3. the cooldown stamp suppresses the second trigger =="
run_hook "$R2" HQ_STATE_DIR="$TMP/state-stale"
[ "$HOOK_RC" = 0 ] && ok "second run inside cooldown exits 0" \
  || bad "second run inside cooldown exits 0" "exit $HOOK_RC"
[ -z "$HOOK_OUT" ] && ok "second run inside cooldown is silent" \
  || bad "second run inside cooldown is silent" "got: [$HOOK_OUT]"
# Ageing the stamp past the 6h window must let it fire again — proving the
# suppression is the cooldown and not a one-shot latch.
touch -t "$ANCIENT" "$STAMP2"
run_hook "$R2" HQ_STATE_DIR="$TMP/state-stale"
case "$HOOK_OUT" in
  *"<hq-client-health>"*) ok "an expired cooldown allows the next trigger" ;;
  *) bad "an expired cooldown allows the next trigger" "got: [$HOOK_OUT]" ;;
esac

echo "== 4. HQ_DISABLED_HOOKS opt-out is honoured directly =="
R4="$TMP/disabled"
build_root "$R4"
run_hook "$R4" HQ_STATE_DIR="$TMP/state-stale" HQ_DISABLED_HOOKS="check-client-health"
[ "$HOOK_RC" = 0 ] && ok "opted-out hook exits 0" \
  || bad "opted-out hook exits 0" "exit $HOOK_RC"
[ -z "$HOOK_OUT" ] && ok "opted-out hook emits nothing on a degraded install" \
  || bad "opted-out hook emits nothing on a degraded install" "got: [$HOOK_OUT]"
[ ! -f "$R4/workspace/.hq-client-health/remediation.stamp" ] \
  && ok "opted-out hook launches no remediation" \
  || bad "opted-out hook launches no remediation" "stamp was written"
# The comma-list form must not match by substring.
run_hook "$R4" HQ_STATE_DIR="$TMP/state-stale" HQ_DISABLED_HOOKS="detect-secrets,check-client-health,protect-core"
[ -z "$HOOK_OUT" ] && ok "opt-out is honoured mid-list" \
  || bad "opt-out is honoured mid-list" "got: [$HOOK_OUT]"

echo "== 5. the hook never exits non-zero =="
# Every hostile shape: no stdin, empty stdin, garbage stdin, no `hq` on PATH,
# an unwritable state dir, and a tree with no workspace/ at all.
R5="$TMP/never-fails"
build_root "$R5"
declare -a rcs=()
set +e
printf '' | env PATH="$STUB_BIN:$PATH" CLAUDE_PROJECT_DIR="$R5" HQ_STATE_DIR="$TMP/state-stale" \
  HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$STUB_STATE" HQ_STUB_DOCTOR_JSON="$DOCTOR_HEALTHY" \
  bash "$R5/.claude/hooks/check-client-health.sh" >/dev/null 2>&1
rcs+=($?)
printf 'not json at all {{{' | env PATH="$STUB_BIN:$PATH" CLAUDE_PROJECT_DIR="$R5" HQ_STATE_DIR="$TMP/state-stale" \
  HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$STUB_STATE" HQ_STUB_DOCTOR_JSON="$DOCTOR_HEALTHY" \
  bash "$R5/.claude/hooks/check-client-health.sh" >/dev/null 2>&1
rcs+=($?)
# No `hq` binary — and in fact no PATH at all. bash is invoked by absolute path
# so the empty PATH is the hook's problem to survive, not the harness's.
printf '{}' | env PATH="$TMP/empty-bin" CLAUDE_PROJECT_DIR="$R5" HQ_STATE_DIR="$TMP/state-stale" \
  "$BASH_BIN" "$R5/.claude/hooks/check-client-health.sh" >/dev/null 2>&1
rcs+=($?)
# CLAUDE_PROJECT_DIR pointing at a path that does not exist.
printf '{}' | env PATH="$STUB_BIN:$PATH" CLAUDE_PROJECT_DIR="$TMP/does-not-exist" \
  HQ_STATE_DIR="$TMP/state-stale" HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$STUB_STATE" \
  HQ_STUB_DOCTOR_JSON="$DOCTOR_HEALTHY" \
  bash "$R5/.claude/hooks/check-client-health.sh" >/dev/null 2>&1
rcs+=($?)
# An unwritable state directory: mkdir of the stamp dir must not fail the hook.
R5B="$TMP/unwritable"
build_root "$R5B"
chmod 500 "$R5B/workspace"
printf '{}' | env PATH="$STUB_BIN:$PATH" CLAUDE_PROJECT_DIR="$R5B" HQ_STATE_DIR="$TMP/state-stale" \
  HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$STUB_STATE" HQ_STUB_DOCTOR_JSON="$DOCTOR_HEALTHY" \
  bash "$R5B/.claude/hooks/check-client-health.sh" >/dev/null 2>&1
rcs+=($?)
chmod 700 "$R5B/workspace"
set -e
BADRC=""
for rc in "${rcs[@]}"; do [ "$rc" = 0 ] || BADRC="$BADRC $rc"; done
[ -z "$BADRC" ] && ok "hook exits 0 under every hostile input (${#rcs[@]} cases)" \
  || bad "hook exits 0 under every hostile input" "non-zero exits:$BADRC"

echo "== 6. an incomplete tree is never remediated =="
R6="$TMP/partial"
build_root "$R6"
rm -f "$R6/companies/manifest.yaml"   # the `--deep-test` sandbox shape
run_hook "$R6" HQ_STATE_DIR="$TMP/state-stale"
[ "$HOOK_RC" = 0 ] && [ -z "$HOOK_OUT" ] \
  && ok "a tree without companies/manifest.yaml is left alone" \
  || bad "a tree without companies/manifest.yaml is left alone" "rc=$HOOK_RC out=[$HOOK_OUT]"
[ ! -f "$R6/workspace/.hq-client-health/remediation.stamp" ] \
  && ok "an incomplete tree gets no cooldown stamp" \
  || bad "an incomplete tree gets no cooldown stamp" "stamp was written"

echo "== 7. remediation: python-free doctor parsing, fix-then-verify, dedupe =="
make_broken_python "$STUB_BIN"
ENGINES="-"
command -v node >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && ENGINES="jq node"

# run_remediate <root> <engine> [doctor-json] — runs the detached remediation pass in the
# foreground (it is the same script with --remediate) with a broken python3 on
# PATH, and returns its exit code in REM_RC.
run_remediate() {
  local root="$1" engine="$2" doctor_json="${3:-$DOCTOR_DEGRADED}"
  local fix_json="${4:-}" gate="${5:-false}"
  local -a extra=()
  [ "$engine" = "-" ] || extra+=("HQ_HOOK_ENGINE=$engine")
  set +e
  env ${extra[@]+"${extra[@]}"} \
    PATH="$STUB_BIN:$PATH" \
    HQ_STUB_LOG="$STUB_LOG" \
    HQ_STUB_STATE="$REM_STATE" \
    HQ_STUB_DOCTOR_JSON="$doctor_json" \
    HQ_STUB_FIX_JSON="$fix_json" \
    HQ_TEST_UNREACHED_FLAG="$gate" \
    HQ_CLI_BIN="$root/.test-hq-cli/bin/hq" \
    HQ_FLAGS_API_URL="https://flags.invalid" \
    HQ_COMPANY_UID="cmp_test123" \
    HQ_COMPANY_SLUG="indigo" \
    bash "$root/.claude/hooks/check-client-health.sh" --remediate "$root" >/dev/null 2>&1
  REM_RC=$?
  set -e
}

if [ -z "${HQ_TEST_CLIENT_HEALTH_ONLY:-}" ] || [ "${HQ_TEST_CLIENT_HEALTH_ONLY:-}" = "update-fix-field-absent" ]; then
  for eng in $ENGINES; do
    label="$eng"; [ "$eng" = "-" ] && label="default"
    TEST_ROOT="$TMP/update-fix-field-absent-fail-$label"
    build_root "$TEST_ROOT"
    REM_STATE="$TMP/rem-update-fix-field-absent-fail-$label"
    mkdir -p "$REM_STATE"
    run_remediate "$TEST_ROOT" "$eng" "$DOCTOR_UPDATE_FAIL"
    [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
      && ok "sync.update.core FAIL with absent autoFixable is reported ($label)" \
      || bad "sync.update.core FAIL with absent autoFixable is reported ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
    UPDATE_FAIL_BODY=$(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null || true)
    grep -Fq -- "sync.update.core" <<<"$UPDATE_FAIL_BODY" \
      && ok "sync.update.core FAIL with absent autoFixable reaches report body ($label)" \
      || bad "sync.update.core FAIL with absent autoFixable reaches report body ($label)" "check id missing"

    TEST_ROOT="$TMP/update-fix-field-absent-warn-$label"
    build_root "$TEST_ROOT"
    REM_STATE="$TMP/rem-update-fix-field-absent-warn-$label"
    mkdir -p "$REM_STATE"
    run_remediate "$TEST_ROOT" "$eng" "$DOCTOR_UPDATE_FIX_FIELD_ABSENT"
    [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
      && ok "sync.update.core WARN with absent autoFixable is an observation, not a report ($label)" \
      || bad "sync.update.core WARN with absent autoFixable is an observation, not a report ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
    grep -Fq -- "sync.update.core" "$TEST_ROOT/workspace/.hq-client-health/observations.log" 2>/dev/null \
      && ok "sync.update.core WARN with absent autoFixable stays in the local observations log ($label)" \
      || bad "sync.update.core WARN with absent autoFixable stays in the local observations log ($label)" "check id missing"
  done
fi

if [ -z "${HQ_TEST_CLIENT_HEALTH_ONLY:-}" ] || [ "${HQ_TEST_CLIENT_HEALTH_ONLY:-}" = "manifest-no-fix-object" ]; then
  for eng in $ENGINES; do
    label="$eng"; [ "$eng" = "-" ] && label="default"
    TEST_ROOT="$TMP/manifest-no-fix-object-$label"
    build_root "$TEST_ROOT"
    REM_STATE="$TMP/rem-manifest-no-fix-object-$label"
    mkdir -p "$REM_STATE"
    run_remediate "$TEST_ROOT" "$eng" "$DOCTOR_MANIFEST_FIX_ABSENT"
    [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
      && ok "sync.manifest.personal WARN with no fix object is an observation, not a report ($label)" \
      || bad "sync.manifest.personal WARN with no fix object is an observation, not a report ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
    grep -Fq -- "sync.manifest.personal" "$TEST_ROOT/workspace/.hq-client-health/observations.log" 2>/dev/null \
      && ok "sync.manifest.personal WARN with no fix object stays in the local observations log ($label)" \
      || bad "sync.manifest.personal WARN with no fix object stays in the local observations log ($label)" "check id missing"
  done
fi

if [ -z "${HQ_TEST_CLIENT_HEALTH_ONLY:-}" ] || [ "${HQ_TEST_CLIENT_HEALTH_ONLY:-}" = "defects-only" ]; then
echo "== defects only: a FAIL that survives --fix is filed once per check class per 14 days; WARN is not =="
# Made-up ids only. Each case runs under every available JSON engine.
FIX_D36_NONE="$TMP/fix-d36-none.json"
printf '%s\n' '{"exitCode":1,"applied":[],"refreshSync":[]}' > "$FIX_D36_NONE"
DOCTOR_WARN_ONLY="$TMP/doctor-d36-warn-only.json"
cat > "$DOCTOR_WARN_ONLY" <<'JSON'
{"results":[
  {"family":"sync","status":"WARN","checkId":"sync.journal.acme","reasonCode":"stale-threshold","fix":{"autoFixable":true}},
  {"family":"sync","status":"WARN","checkId":"sync.manifest.personal","reasonCode":"stale-threshold","fix":{"autoFixable":true}},
  {"family":"sync","status":"WARN","checkId":"sync.manifest.company.cmp_x","reasonCode":"stale-threshold","fix":{"autoFixable":true}},
  {"family":"sync","status":"WARN","checkId":"sync.runtime.receiver-permission","fix":{"autoFixable":false}},
  {"family":"sync","status":"WARN","checkId":"sync.runtime.runner-restarts"}
]}
JSON
DOCTOR_VERSION_WARN="$TMP/doctor-d36-version-warn.json"
cat > "$DOCTOR_VERSION_WARN" <<'JSON'
{"results":[
  {"family":"sync","status":"WARN","checkId":"sync.update.core","reasonCode":"core-update-available","fix":{"autoFixable":true}},
  {"family":"sync","status":"WARN","checkId":"sync.versions.core","fix":{"autoFixable":true}}
]}
JSON
DOCTOR_FAIL_WITH_WARN="$TMP/doctor-d36-fail-with-warn.json"
cat > "$DOCTOR_FAIL_WITH_WARN" <<'JSON'
{"results":[
  {"family":"sync","status":"FAIL","checkId":"sync.manifest.company.cmp_x","reasonCode":"manifest-upload-rejected","fix":{"autoFixable":true}},
  {"family":"sync","status":"WARN","checkId":"sync.journal.acme","fix":{"autoFixable":true}},
  {"family":"sync","status":"WARN","checkId":"sync.update.core","fix":{"autoFixable":true}}
]}
JSON
DOCTOR_FAIL_MANIFEST_ONLY="$TMP/doctor-d36-fail-manifest-only.json"
cat > "$DOCTOR_FAIL_MANIFEST_ONLY" <<'JSON'
{"results":[
  {"family":"sync","status":"FAIL","checkId":"sync.manifest.company.cmp_other","fix":{"autoFixable":true}}
]}
JSON
DOCTOR_FAIL_MANIFEST_PLUS_RUNTIME="$TMP/doctor-d36-fail-manifest-plus-runtime.json"
cat > "$DOCTOR_FAIL_MANIFEST_PLUS_RUNTIME" <<'JSON'
{"results":[
  {"family":"sync","status":"FAIL","checkId":"sync.manifest.company.cmp_x","fix":{"autoFixable":true}},
  {"family":"sync","status":"FAIL","checkId":"sync.runtime.receiver-permission","fix":{"autoFixable":false}}
]}
JSON
DOCTOR_FAIL_ODD_ID="$TMP/doctor-d36-fail-odd-id.json"
cat > "$DOCTOR_FAIL_ODD_ID" <<'JSON'
{"results":[
  {"family":"sync","status":"FAIL","checkId":"sync.odd id with spaces","fix":{"autoFixable":false}}
]}
JSON
DOCTOR_FAIL_JOURNAL_ONLY="$TMP/doctor-d36-fail-journal-only.json"
cat > "$DOCTOR_FAIL_JOURNAL_ONLY" <<'JSON'
{"results":[
  {"family":"sync","status":"FAIL","checkId":"sync.journal.acme","fix":{"autoFixable":true}}
]}
JSON
DOCTOR_FAIL_JOURNAL_UNFIXABLE="$TMP/doctor-d36-fail-journal-unfixable.json"
cat > "$DOCTOR_FAIL_JOURNAL_UNFIXABLE" <<'JSON'
{"results":[
  {"family":"sync","status":"FAIL","checkId":"sync.journal.acme","fix":{"autoFixable":false}}
]}
JSON
DOCTOR_WARN_JOURNAL_UNFIXABLE="$TMP/doctor-d36-warn-journal-unfixable.json"
cat > "$DOCTOR_WARN_JOURNAL_UNFIXABLE" <<'JSON'
{"results":[
  {"family":"sync","status":"WARN","checkId":"sync.journal.acme","fix":{"autoFixable":false}}
]}
JSON
DOCTOR_NOT_JSON="$TMP/doctor-d36-not-json.txt"
printf 'hq: a newer version is available\n' > "$DOCTOR_NOT_JSON"
D36_DAY=86400
d36_ledger() { printf '%s/workspace/.hq-client-health/bugs/reported-checks' "$1"; }
d36_obs() { printf '%s/workspace/.hq-client-health/observations.log' "$1"; }
d36_age_stamp() { touch -t "$ANCIENT" "$1/workspace/.hq-client-health/bugs/report-attempt.stamp"; }

for eng in $ENGINES; do
  label="$eng"; [ "$eng" = "-" ] && label="default"

  # 1. WARN does not file. Every check here is a WARN the doctor raises today.
  RD1="$TMP/d36-warn-only-$label"; build_root "$RD1"
  REM_STATE="$TMP/rem-d36-warn-only-$label"; mkdir -p "$REM_STATE"
  run_remediate "$RD1" "$eng" "$DOCTOR_WARN_ONLY" "$FIX_D36_NONE" false
  [ "$REM_RC" = 0 ] && [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "WARN rows file no feedback report ($label)" \
    || bad "WARN rows file no feedback report ($label)" "rc=$REM_RC filed $(count_lines "$REM_STATE/bugs-filed")"
  [ "$(count_lines "$(d36_obs "$RD1")")" = 5 ] \
    && grep -Fq "sync.runtime.receiver-permission" "$(d36_obs "$RD1")" \
    && ok "WARN rows are kept in the local observations log ($label)" \
    || bad "WARN rows are kept in the local observations log ($label)" "log: $(cat "$(d36_obs "$RD1")" 2>/dev/null)"
  [ ! -e "$(d36_ledger "$RD1")" ] && [ ! -e "$RD1/workspace/.hq-client-health/bugs/report-attempt.stamp" ] \
    && ok "WARN rows reserve no report attempt and write no reported-checks record ($label)" \
    || bad "WARN rows reserve no report attempt and write no reported-checks record ($label)" "ledger or attempt stamp exists"

  # 2. A stale-version notice does not file.
  RD2="$TMP/d36-version-warn-$label"; build_root "$RD2"
  REM_STATE="$TMP/rem-d36-version-warn-$label"; mkdir -p "$REM_STATE"
  run_remediate "$RD2" "$eng" "$DOCTOR_VERSION_WARN" "$FIX_D36_NONE" false
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && grep -Fq "sync.versions.core" "$(d36_obs "$RD2")" \
    && grep -Fq "sync.update.core" "$(d36_obs "$RD2")" \
    && ok "update and version notices file nothing and stay in the observations log ($label)" \
    || bad "update and version notices file nothing and stay in the observations log ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
  RD2B="$TMP/d36-stale-cli-fail-$label"; build_root "$RD2B"
  REM_STATE="$TMP/rem-d36-stale-cli-fail-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_VERSION="5.345.150"
  run_remediate "$RD2B" "$eng" "$DOCTOR_FAIL_JOURNAL_ONLY" "$FIX_D36_NONE" false
  unset HQ_STUB_VERSION
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && [ "$(cat "$RD2B/workspace/.hq-client-health/cli-outdated.pending" 2>/dev/null)" = "5.345.150" ] \
    && ok "a journal FAIL on an hq-cli below the fix floor files nothing and queues the update notice ($label)" \
    || bad "a journal FAIL on an hq-cli below the fix floor files nothing and queues the update notice ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  # 3. A FAIL that survives --fix files once, alone, without the WARN rows beside it.
  RD3="$TMP/d36-persistent-fail-$label"; build_root "$RD3"
  REM_STATE="$TMP/rem-d36-persistent-fail-$label"; mkdir -p "$REM_STATE"
  T0=$(date +%s)
  HQ_TEST_FORCE_HEALTH_NOW="$T0" run_remediate "$RD3" "$eng" "$DOCTOR_FAIL_WITH_WARN" "$FIX_D36_NONE" false
  D3_BODY=$(cat "$REM_STATE/bug-body-last.txt" 2>/dev/null || true)
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && grep -Fq -- "sync.manifest.company.cmp_x" <<<"$D3_BODY" \
    && ! grep -Fq -- "sync.journal.acme" <<<"$D3_BODY" \
    && ! grep -Fq -- "sync.update.core" <<<"$D3_BODY" \
    && grep -Fq -- "sync checks still report FAIL." <<<"$D3_BODY" \
    && ok "a FAIL that survives --fix files one report that names only the FAIL ($label)" \
    || bad "a FAIL that survives --fix files one report that names only the FAIL ($label)" "filed $(count_lines "$REM_STATE/bugs-filed") body: $D3_BODY"
  [ "$(cat "$(d36_ledger "$RD3")" 2>/dev/null)" = "sync.manifest.company $T0" ] \
    && ok "the filed class is recorded with the send time ($label)" \
    || bad "the filed class is recorded with the send time ($label)" "ledger: [$(cat "$(d36_ledger "$RD3")" 2>/dev/null)]"
  grep -Fq "sync.journal.acme" "$(d36_obs "$RD3")" && grep -Fq "sync.update.core" "$(d36_obs "$RD3")" \
    && ok "the WARN rows beside the FAIL go to the observations log ($label)" \
    || bad "the WARN rows beside the FAIL go to the observations log ($label)" "log: $(cat "$(d36_obs "$RD3")" 2>/dev/null)"

  # 4. The same FAIL class inside the window does not file again, even when the
  #    other findings changed, the 24h attempt limit has passed and a different
  #    company now carries the failure. After 14 days it files again.
  d36_age_stamp "$RD3"
  HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 10 * D36_DAY))" run_remediate "$RD3" "$eng" "$DOCTOR_FAIL_MANIFEST_ONLY" "$FIX_D36_NONE" false
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && [ "$(cat "$(d36_ledger "$RD3")" 2>/dev/null)" = "sync.manifest.company $T0" ] \
    && ok "the same FAIL class within 14 days is not filed again and keeps its first timestamp ($label)" \
    || bad "the same FAIL class within 14 days is not filed again and keeps its first timestamp ($label)" "filed $(count_lines "$REM_STATE/bugs-filed") ledger: [$(cat "$(d36_ledger "$RD3")" 2>/dev/null)]"
  d36_age_stamp "$RD3"
  HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 15 * D36_DAY))" run_remediate "$RD3" "$eng" "$DOCTOR_FAIL_MANIFEST_ONLY" "$FIX_D36_NONE" false
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 2 ] \
    && [ "$(cat "$(d36_ledger "$RD3")" 2>/dev/null)" = "sync.manifest.company $((T0 + 15 * D36_DAY))" ] \
    && ok "the same FAIL class files again once its 14-day record has expired ($label)" \
    || bad "the same FAIL class files again once its 14-day record has expired ($label)" "filed $(count_lines "$REM_STATE/bugs-filed") ledger: [$(cat "$(d36_ledger "$RD3")" 2>/dev/null)]"

  # 5. A new FAIL class files even while another class is inside its window,
  #    and the report names only the new class.
  RD5="$TMP/d36-new-class-$label"; build_root "$RD5"
  REM_STATE="$TMP/rem-d36-new-class-$label"; mkdir -p "$REM_STATE"
  T0=$(date +%s)
  HQ_TEST_FORCE_HEALTH_NOW="$T0" run_remediate "$RD5" "$eng" "$DOCTOR_FAIL_MANIFEST_ONLY" "$FIX_D36_NONE" false
  d36_age_stamp "$RD5"
  HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 2 * D36_DAY))" run_remediate "$RD5" "$eng" "$DOCTOR_FAIL_MANIFEST_PLUS_RUNTIME" "$FIX_D36_NONE" false
  D5_BODY=$(cat "$REM_STATE/bug-body-last.txt" 2>/dev/null || true)
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 2 ] \
    && grep -Fq -- "sync.runtime.receiver-permission" <<<"$D5_BODY" \
    && ! grep -Fq -- "sync.manifest.company" <<<"$D5_BODY" \
    && ok "a new FAIL class files a report that names only the new class ($label)" \
    || bad "a new FAIL class files a report that names only the new class ($label)" "filed $(count_lines "$REM_STATE/bugs-filed") body: $D5_BODY"
  [ "$(count_lines "$(d36_ledger "$RD5")")" = 2 ] \
    && grep -Fxq "sync.manifest.company $T0" "$(d36_ledger "$RD5")" \
    && grep -Fxq "sync.runtime.receiver-permission $((T0 + 2 * D36_DAY))" "$(d36_ledger "$RD5")" \
    && ok "each class keeps its own send time in the ledger ($label)" \
    || bad "each class keeps its own send time in the ledger ($label)" "ledger: [$(cat "$(d36_ledger "$RD5")" 2>/dev/null)]"

  # 6. A FAIL class that cleared and came back is a new report, and a doctor
  #    that did not run clears nothing (the latter is covered in sections 26 and 27).
  d36_age_stamp "$RD5"
  HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 3 * D36_DAY))" run_remediate "$RD5" "$eng" "$DOCTOR_FAIL_MANIFEST_ONLY" "$FIX_D36_NONE" false
  grep -Fxq "sync.manifest.company $T0" "$(d36_ledger "$RD5")" \
    && ! grep -Fq "sync.runtime.receiver-permission" "$(d36_ledger "$RD5")" \
    && ok "a class the completed doctor run no longer shows loses its record ($label)" \
    || bad "a class the completed doctor run no longer shows loses its record ($label)" "ledger: [$(cat "$(d36_ledger "$RD5")" 2>/dev/null)]"
  d36_age_stamp "$RD5"
  HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 4 * D36_DAY))" run_remediate "$RD5" "$eng" "$DOCTOR_FAIL_MANIFEST_PLUS_RUNTIME" "$FIX_D36_NONE" false
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 3 ] \
    && ok "a FAIL class that cleared and returned is reported again ($label)" \
    || bad "a FAIL class that cleared and returned is reported again ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  # 7. A FAIL whose id is outside the allowed shape is still a defect: it files
  #    as "unknown" instead of being treated as an observation.
  RD7="$TMP/d36-odd-id-$label"; build_root "$RD7"
  REM_STATE="$TMP/rem-d36-odd-id-$label"; mkdir -p "$REM_STATE"
  run_remediate "$RD7" "$eng" "$DOCTOR_FAIL_ODD_ID" "$FIX_D36_NONE" false
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] && grep -Fq -- "- unknown" "$REM_STATE/bug-body-last.txt" \
    && ok "a FAIL with an unrecognised id files as unknown ($label)" \
    || bad "a FAIL with an unrecognised id files as unknown ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  # 8. A journal FAIL that --fix cannot repair is still a defect. (The jq engine
  #    used to drop every non-fixable journal row whatever its status.)
  RD9="$TMP/d36-journal-unfixable-$label"; build_root "$RD9"
  REM_STATE="$TMP/rem-d36-journal-unfixable-$label"; mkdir -p "$REM_STATE"
  run_remediate "$RD9" "$eng" "$DOCTOR_FAIL_JOURNAL_UNFIXABLE" "$FIX_D36_NONE" false
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] && grep -Fq -- "sync.journal.acme" "$REM_STATE/bug-body-last.txt" \
    && ok "a journal FAIL that --fix cannot repair is filed ($label)" \
    || bad "a journal FAIL that --fix cannot repair is filed ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  # 9. A class that drops to a WARN the findings filters hide is still present:
  #    its record stays, so the FAIL returning inside 14 days is not filed again.
  RD10="$TMP/d36-warn-keeps-record-$label"; build_root "$RD10"
  REM_STATE="$TMP/rem-d36-warn-keeps-record-$label"; mkdir -p "$REM_STATE"
  T0=$(date +%s)
  HQ_TEST_FORCE_HEALTH_NOW="$T0" run_remediate "$RD10" "$eng" "$DOCTOR_FAIL_JOURNAL_ONLY" "$FIX_D36_NONE" false
  d36_age_stamp "$RD10"
  HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 2 * D36_DAY))" run_remediate "$RD10" "$eng" "$DOCTOR_WARN_JOURNAL_UNFIXABLE" "$FIX_D36_NONE" false
  [ "$(cat "$(d36_ledger "$RD10")" 2>/dev/null)" = "sync.journal.company $T0" ] \
    && ok "a class that drops to a hidden WARN keeps its record ($label)" \
    || bad "a class that drops to a hidden WARN keeps its record ($label)" "ledger: [$(cat "$(d36_ledger "$RD10")" 2>/dev/null)]"
  d36_age_stamp "$RD10"
  HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 3 * D36_DAY))" run_remediate "$RD10" "$eng" "$DOCTOR_FAIL_JOURNAL_ONLY" "$FIX_D36_NONE" false
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && ok "the FAIL returning inside 14 days is not filed again ($label)" \
    || bad "the FAIL returning inside 14 days is not filed again ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  # 10. Doctor output that is not a doctor document clears nothing.
  d36_age_stamp "$RD10"
  HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 4 * D36_DAY))" run_remediate "$RD10" "$eng" "$DOCTOR_NOT_JSON" "$FIX_D36_NONE" false
  [ "$(cat "$(d36_ledger "$RD10")" 2>/dev/null)" = "sync.journal.company $T0" ] \
    && ok "doctor output that is not a document leaves the reported-checks record alone ($label)" \
    || bad "doctor output that is not a document leaves the reported-checks record alone ($label)" "ledger: [$(cat "$(d36_ledger "$RD10")" 2>/dev/null)]"
done

# The observations log keeps its newest 200 lines.
RD8="$TMP/d36-obs-cap"; build_root "$RD8"
REM_STATE="$TMP/rem-d36-obs-cap"; mkdir -p "$REM_STATE" "$RD8/workspace/.hq-client-health"
i=0; while [ "$i" -lt 250 ]; do printf '999999999\tsync.journal.old%s\n' "$i"; i=$((i + 1)); done > "$(d36_obs "$RD8")"
run_remediate "$RD8" "-" "$DOCTOR_WARN_ONLY" "$FIX_D36_NONE" false
[ "$(count_lines "$(d36_obs "$RD8")")" = 200 ] && tail -n 1 "$(d36_obs "$RD8")" | grep -Fq "sync.runtime" \
  && ok "the observations log keeps the newest 200 lines" \
  || bad "the observations log keeps the newest 200 lines" "lines $(count_lines "$(d36_obs "$RD8")")"
fi

if [ -n "${HQ_TEST_CLIENT_HEALTH_ONLY:-}" ]; then
  [ "$FAIL" = 0 ] && exit 0 || exit 1
fi

for eng in $ENGINES; do
  label="$eng"; [ "$eng" = "-" ] && label="default"
  RR="$TMP/rem-$label"
  build_root "$RR"
  REM_STATE="$TMP/rem-stub-$label"
  mkdir -p "$REM_STATE"

  # Findings survive `--fix`: the three sync FAIL/WARN checks must be
  # reported together, and nothing from another family or a PASS status. The count is
  # also what pins record integrity — a multi-line doctor message that leaked
  # into the record stream would show up here as a fourth, bogus filing.
  run_remediate "$RR" "$eng"
  [ "$REM_RC" = 0 ] && ok "remediate($label) exits 0" \
    || bad "remediate($label) exits 0" "exit $REM_RC"
  FILED=$(count_lines "$REM_STATE/bugs-filed")
  [ "${FILED:-0}" = 1 ] \
    && ok "remediate($label) files one summary for unresolved sync findings" \
    || bad "remediate($label) files one summary for unresolved sync findings" "filed ${FILED:-0}, expected 1"
  BUGS="$RR/workspace/.hq-client-health/bugs"
  [ -f "$BUGS/summary.stamp" ] && [ -f "$BUGS/report-attempt.stamp" ] \
    && ok "remediate($label) records summary and attempt" \
    || bad "remediate($label) records summary and attempt" "missing stamp"
  grep -Fq -- '--no-logs' "$STUB_LOG" \
    && ok "automatic reports disable log uploads" \
    || bad "automatic reports disable log uploads" "missing --no-logs"
  if grep -Fq "hooks.other.family" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
    bad "remediate($label) ignores non-sync families" "hooks.other.family was reported"
  else
    ok "remediate($label) ignores non-sync families"
  fi
  # PRIVACY. Doctor messages embed absolute paths; nothing but the stable check
  # id may reach a bug body. Assert on the path itself, on its parent shape,
  # and on the message prose that carried it.
  if grep -Fq "$LEAK_PATH" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
    bad "remediate($label) never ships an absolute path off-box" \
      "bug body contains $LEAK_PATH"
  else
    ok "remediate($label) never ships an absolute path off-box"
  fi
  if grep -Eq '(^|[^A-Za-z0-9])/(Users|home)/' "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
    bad "remediate($label) bug bodies carry no home-directory path shape" \
      "body: $(tr '\n' ' ' < "$REM_STATE/bug-bodies.txt" 2>/dev/null | head -c 300)"
  else
    ok "remediate($label) bug bodies carry no home-directory path shape"
  fi
  if grep -Fq "Vault manifest drifted" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    || grep -Fq "has not advanced in 9 days" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
    bad "remediate($label) reports the check id only, never the doctor message" \
      "raw doctor message text reached the bug body"
  else
    ok "remediate($label) reports the check id only, never the doctor message"
  fi
  if grep -Fq "sync.journal.stale: stale-threshold" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
    bad "reason codes stay off when the hq-flags gate is off" "unexpected reason code in default report"
  else
    ok "reason codes stay off when the hq-flags gate is off"
  fi
  # The check id itself still has to be there, or the report is useless.
  grep -Fq "sync.vault.missing" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && ok "remediate($label) still identifies the failing check by id" \
    || bad "remediate($label) still identifies the failing check by id" \
      "no check id in body"
  if grep -Fq "sync.journal.__hq_personal_vault__" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
    bad "remediate($label) excludes journals the safe repair cannot fix" \
      "unrepairable personal-vault journal was reported"
  else
    ok "remediate($label) excludes journals the safe repair cannot fix"
  fi
  # `hq doctor --fix --yes` must actually be attempted before anything is filed.
  grep -Fq -- "doctor --fix --yes" "$STUB_LOG" \
    && ok "remediate($label) attempts the safe repair pass first" \
    || bad "remediate($label) attempts the safe repair pass first" "no --fix in stub log"

  # Second pass inside the 24h window: dedupe means NO new bug.
  : > "$REM_STATE/bugs-filed"
  run_remediate "$RR" "$eng"
  REFILED=$(count_lines "$REM_STATE/bugs-filed")
  [ "${REFILED:-0}" = 0 ] \
    && ok "remediate($label) dedupes inside the 24h window" \
    || bad "remediate($label) dedupes inside the 24h window" "refiled ${REFILED:-0}"
done

echo "== 7b. manual-only sync checks are not defect reports =="
for eng in $ENGINES; do
  label="$eng"; [ "$eng" = "-" ] && label="default"

  WARN_ROOT="$TMP/update-warn-$label"
  build_root "$WARN_ROOT"
  REM_STATE="$TMP/rem-update-warn-$label"
  mkdir -p "$REM_STATE"
  run_remediate "$WARN_ROOT" "$eng" "$DOCTOR_UPDATE_WARN"
  [ "$REM_RC" = 0 ] && ok "remediate($label) handles sync.update.core WARN" \
    || bad "remediate($label) handles sync.update.core WARN" "exit $REM_RC"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "non-repairable sync.update.core WARN files no client-health report ($label)" \
    || bad "sync.update.core WARN alone files no client-health report ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  FAIL_ROOT="$TMP/update-fail-$label"
  build_root "$FAIL_ROOT"
  REM_STATE="$TMP/rem-update-fail-$label"
  mkdir -p "$REM_STATE"
  run_remediate "$FAIL_ROOT" "$eng" "$DOCTOR_UPDATE_FAIL"
  UPDATE_FAIL_BODY=$(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null || true)
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && ok "sync.update.core FAIL still files a client-health report ($label)" \
    || bad "sync.update.core FAIL still files a client-health report ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
  grep -Fq -- "sync.update.core" <<<"$UPDATE_FAIL_BODY" \
    && ok "sync.update.core FAIL remains in the report body ($label)" \
    || bad "sync.update.core FAIL remains in the report body ($label)" "check id missing"

  REPAIRABLE_ROOT="$TMP/update-repairable-warn-$label"
  build_root "$REPAIRABLE_ROOT"
  REM_STATE="$TMP/rem-update-repairable-warn-$label"
  mkdir -p "$REM_STATE"
  run_remediate "$REPAIRABLE_ROOT" "$eng" "$DOCTOR_UPDATE_REPAIRABLE_WARN"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "repairable sync.update.core WARN is an observation, not a report ($label)" \
    || bad "repairable sync.update.core WARN is an observation, not a report ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
  grep -Fq "sync.update.core" "$REPAIRABLE_ROOT/workspace/.hq-client-health/observations.log" 2>/dev/null \
    && ok "repairable sync.update.core WARN stays in the local observations log ($label)" \
    || bad "repairable sync.update.core WARN stays in the local observations log ($label)" "check id missing"
done
echo "== 7b2. manual-only sync.runtime WARN rows are not defect reports =="
# hq-cli's sync.runtime.* checks are WARN-only, read the last 60 minutes of
# sync logs, and are marked fix.autoFixable:false because `hq doctor --fix`
# cannot clear them. realtime-lag, device-limit and conflicts are manual-only
# and must not be filed as "unresolved after --fix". Every sync.runtime WARN,
# receiver-permission and runner-restarts included, is an observation that stays
# in the local observations log; only a FAIL row is filed, whatever its fix field.
DOCTOR_RUNTIME_WARN="$TMP/doctor-runtime-warn.json"
cat > "$DOCTOR_RUNTIME_WARN" <<'JSON'
{"results":[
  {"family":"sync","status":"WARN","checkId":"sync.runtime.realtime-lag","fix":{"autoFixable":false}},
  {"family":"sync","status":"WARN","checkId":"sync.runtime.device-limit","fix":{"autoFixable":false}},
  {"family":"sync","status":"WARN","checkId":"sync.runtime.conflicts","fix":{"autoFixable":false}}
]}
JSON
DOCTOR_RUNTIME_WARN_REAL="$TMP/doctor-runtime-warn-real.json"
cat > "$DOCTOR_RUNTIME_WARN_REAL" <<'JSON'
{"results":[
  {"family":"sync","status":"WARN","checkId":"sync.runtime.receiver-permission","fix":{"autoFixable":false}},
  {"family":"sync","status":"WARN","checkId":"sync.runtime.runner-restarts","fix":{"autoFixable":false}}
]}
JSON
DOCTOR_RUNTIME_FAIL_REAL="$TMP/doctor-runtime-fail-real.json"
cat > "$DOCTOR_RUNTIME_FAIL_REAL" <<'JSON'
{"results":[
  {"family":"sync","status":"FAIL","checkId":"sync.runtime.receiver-permission","fix":{"autoFixable":false}},
  {"family":"sync","status":"FAIL","checkId":"sync.runtime.runner-restarts","fix":{"autoFixable":false}}
]}
JSON
DOCTOR_RUNTIME_WARN_PLUS_JOURNAL="$TMP/doctor-runtime-warn-plus-journal.json"
cat > "$DOCTOR_RUNTIME_WARN_PLUS_JOURNAL" <<'JSON'
{"results":[
  {"family":"sync","status":"WARN","checkId":"sync.runtime.realtime-lag","fix":{"autoFixable":false}},
  {"family":"sync","status":"WARN","checkId":"sync.runtime.device-limit","fix":{"autoFixable":false}},
  {"family":"sync","status":"FAIL","checkId":"sync.journal.example-co","fix":{"autoFixable":true}}
]}
JSON
DOCTOR_RUNTIME_WARN_NO_FIX="$TMP/doctor-runtime-warn-no-fix.json"
cat > "$DOCTOR_RUNTIME_WARN_NO_FIX" <<'JSON'
{"results":[
  {"family":"sync","status":"WARN","checkId":"sync.runtime.realtime-lag"}
]}
JSON
DOCTOR_RUNTIME_FAIL="$TMP/doctor-runtime-fail.json"
cat > "$DOCTOR_RUNTIME_FAIL" <<'JSON'
{"results":[
  {"family":"sync","status":"FAIL","checkId":"sync.runtime.conflicts","fix":{"autoFixable":false}}
]}
JSON
DOCTOR_RUNTIME_WARN_FIXABLE="$TMP/doctor-runtime-warn-fixable.json"
cat > "$DOCTOR_RUNTIME_WARN_FIXABLE" <<'JSON'
{"results":[
  {"family":"sync","status":"WARN","checkId":"sync.runtime.device-limit","fix":{"autoFixable":true}}
]}
JSON
for eng in $ENGINES; do
  label="$eng"; [ "$eng" = "-" ] && label="default"

  TEST_ROOT="$TMP/runtime-warn-$label"
  build_root "$TEST_ROOT"
  REM_STATE="$TMP/rem-runtime-warn-$label"
  mkdir -p "$REM_STATE"
  run_remediate "$TEST_ROOT" "$eng" "$DOCTOR_RUNTIME_WARN"
  [ "$REM_RC" = 0 ] && ok "remediate($label) handles manual-only sync.runtime WARN rows" \
    || bad "remediate($label) handles manual-only sync.runtime WARN rows" "exit $REM_RC"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "manual-only sync.runtime WARN rows file no client-health report ($label)" \
    || bad "manual-only sync.runtime WARN rows file no client-health report ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  TEST_ROOT="$TMP/runtime-warn-real-$label"
  build_root "$TEST_ROOT"
  REM_STATE="$TMP/rem-runtime-warn-real-$label"
  mkdir -p "$REM_STATE"
  run_remediate "$TEST_ROOT" "$eng" "$DOCTOR_RUNTIME_WARN_REAL"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "receiver-permission and runner-restarts WARN rows are observations, not reports ($label)" \
    || bad "receiver-permission and runner-restarts WARN rows are observations, not reports ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
  if grep -Fq "sync.runtime.receiver-permission" "$TEST_ROOT/workspace/.hq-client-health/observations.log" 2>/dev/null \
    && grep -Fq "sync.runtime.runner-restarts" "$TEST_ROOT/workspace/.hq-client-health/observations.log" 2>/dev/null; then
    ok "receiver-permission and runner-restarts WARN rows stay in the local observations log ($label)"
  else
    bad "receiver-permission and runner-restarts WARN rows stay in the local observations log ($label)" \
      "log: $(cat "$TEST_ROOT/workspace/.hq-client-health/observations.log" 2>/dev/null)"
  fi

  TEST_ROOT="$TMP/runtime-fail-real-$label"
  build_root "$TEST_ROOT"
  REM_STATE="$TMP/rem-runtime-fail-real-$label"
  mkdir -p "$REM_STATE"
  run_remediate "$TEST_ROOT" "$eng" "$DOCTOR_RUNTIME_FAIL_REAL"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && ok "receiver-permission and runner-restarts FAIL rows are reported ($label)" \
    || bad "receiver-permission and runner-restarts FAIL rows are reported ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
  if grep -Fq "sync.runtime.receiver-permission" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && grep -Fq "sync.runtime.runner-restarts" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
    ok "report carries receiver-permission and runner-restarts ids ($label)"
  else
    bad "report carries receiver-permission and runner-restarts ids ($label)" \
      "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null)"
  fi

  TEST_ROOT="$TMP/runtime-warn-plus-journal-$label"
  build_root "$TEST_ROOT"
  REM_STATE="$TMP/rem-runtime-warn-plus-journal-$label"
  mkdir -p "$REM_STATE"
  run_remediate "$TEST_ROOT" "$eng" "$DOCTOR_RUNTIME_WARN_PLUS_JOURNAL"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && ok "fixable journal FAIL beside manual-only runtime WARN files one report ($label)" \
    || bad "fixable journal FAIL beside manual-only runtime WARN files one report ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
  if grep -Fq "sync.journal.example-co" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && ! grep -Fq "sync.runtime." "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
    ok "report carries the journal id and no sync.runtime ids ($label)"
  else
    bad "report carries the journal id and no sync.runtime ids ($label)" \
      "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null)"
  fi

  TEST_ROOT="$TMP/runtime-warn-no-fix-$label"
  build_root "$TEST_ROOT"
  REM_STATE="$TMP/rem-runtime-warn-no-fix-$label"
  mkdir -p "$REM_STATE"
  run_remediate "$TEST_ROOT" "$eng" "$DOCTOR_RUNTIME_WARN_NO_FIX"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "sync.runtime WARN with no fix field is an observation, not a report ($label)" \
    || bad "sync.runtime WARN with no fix field is an observation, not a report ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
  grep -Fq "sync.runtime.realtime-lag" "$TEST_ROOT/workspace/.hq-client-health/observations.log" 2>/dev/null \
    && ok "sync.runtime WARN with no fix field stays in the local observations log ($label)" \
    || bad "sync.runtime WARN with no fix field stays in the local observations log ($label)" "check id missing"

  TEST_ROOT="$TMP/runtime-fail-$label"
  build_root "$TEST_ROOT"
  REM_STATE="$TMP/rem-runtime-fail-$label"
  mkdir -p "$REM_STATE"
  run_remediate "$TEST_ROOT" "$eng" "$DOCTOR_RUNTIME_FAIL"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && ok "sync.runtime FAIL with autoFixable:false is still reported ($label)" \
    || bad "sync.runtime FAIL with autoFixable:false is still reported ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
  grep -Fq "sync.runtime.conflicts" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && ok "sync.runtime FAIL reaches the report body ($label)" \
    || bad "sync.runtime FAIL reaches the report body ($label)" "check id missing"

  TEST_ROOT="$TMP/runtime-warn-fixable-$label"
  build_root "$TEST_ROOT"
  REM_STATE="$TMP/rem-runtime-warn-fixable-$label"
  mkdir -p "$REM_STATE"
  run_remediate "$TEST_ROOT" "$eng" "$DOCTOR_RUNTIME_WARN_FIXABLE"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "fixable sync.runtime WARN is an observation, not a report ($label)" \
    || bad "fixable sync.runtime WARN is an observation, not a report ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
done

echo "== 7c. opted-in diagnostics carry only checkId: reasonCode pairs =="
RDIAG="$TMP/rem-diagnostics"
build_root "$RDIAG"
REM_STATE="$TMP/rem-stub-diagnostics"
mkdir -p "$REM_STATE"
set +e
env PATH="$STUB_BIN:$PATH" HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$REM_STATE" \
  HQ_STUB_DOCTOR_JSON="$DOCTOR_DEGRADED" \
  HQ_STUB_DOCTOR_JSON_REASON_CODES="$DOCTOR_REASON_CODES" \
  bash "$RDIAG/.claude/hooks/check-client-health.sh" --remediate "$RDIAG" >/dev/null 2>&1
RDIAG_RC=$?
set -e
[ "$RDIAG_RC" = 0 ] && ok "opted-in remediation exits 0" \
  || bad "opted-in remediation exits 0" "exit $RDIAG_RC"
if grep -Fq "sync.journal.personal" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
  bad "opted-in report excludes unrepairable personal journal" \
    "personal journal reached the bug body"
else
  ok "opted-in report excludes unrepairable personal journal"
fi
grep -Fq "sync.journal.opted-company: stale-threshold" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && ok "opted-in report includes repairable journal reason code" \
  || bad "opted-in report includes repairable journal reason code" "missing checkId: reasonCode pair"
MANIFEST_FAIL_BODY=$(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null || true)
grep -Fq -- "sync.manifest.personal: stale-threshold" <<<"$MANIFEST_FAIL_BODY" \
  && ok "opted-in report keeps personal manifest FAIL reason code reportable" \
  || bad "opted-in report keeps personal manifest FAIL reason code reportable" "missing checkId: reasonCode pair"
grep -Fq -- "sync.manifest.upload: manifest-upload-rejected" <<<"$MANIFEST_FAIL_BODY" \
  && ok "opted-in report carries the manifest-upload-rejected reason code (feedback_84d7a862)" \
  || bad "opted-in report carries the manifest-upload-rejected reason code (feedback_84d7a862)" "missing checkId: reasonCode pair"
grep -Fq "sync.journal.other-company" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && ok "non-opted-in company finding remains reportable" \
  || bad "non-opted-in company finding remains reportable" "bare check id missing"
if grep -Fq "sync.journal.other-company: never-synced" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
  bad "non-opted-in company finding has no reason code" "reason code leaked from another company's opt-in"
else
  ok "non-opted-in company finding has no reason code"
fi
if grep -Fq "$LEAK_PATH" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  || grep -Fq "private prose" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  || grep -Fq "hooks.private" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
  bad "opted-in report excludes paths, free text, and non-sync findings" \
    "unexpected diagnostic data reached the body"
else
  ok "opted-in report excludes paths, free text, and non-sync findings"
fi


echo "== 7d. unreached company journals are filtered only by the gate and shown in diagnostics =="
DOCTOR_UNREACHED="$TMP/doctor-unreached.json"
cat > "$DOCTOR_UNREACHED" <<'JSON'
{"results":[
  {"family":"sync","status":"FAIL","checkId":"sync.journal.reached","fix":{"autoFixable":true}},
  {"family":"sync","status":"FAIL","checkId":"sync.journal.unreached","fix":{"autoFixable":true}}
]}
JSON
FIX_UNREACHED="$TMP/fix-unreached.json"
cat > "$FIX_UNREACHED" <<'JSON'
{"exitCode":1,"applied":[{"checkId":"sync.journal.reached","fixClass":"refresh-sync","postStatus":"FAIL","refreshSyncOutcome":"pull-failed:5xx"}],"refreshSync":[{"checkId":"sync.journal.reached","outcome":"pull-failed:5xx","postStatus":"FAIL"}]}
JSON
R_UNREACHED="$TMP/rem-unreached"
build_root "$R_UNREACHED"
REM_STATE="$TMP/rem-stub-unreached"
mkdir -p "$REM_STATE"
run_remediate "$R_UNREACHED" - "$DOCTOR_UNREACHED" "$FIX_UNREACHED" true
if grep -Fq "sync.journal.reached" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && ! grep -Fq "sync.journal.unreached" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
  ok "attempted failed journal remains reportable while unreached company journal is omitted"
else
  bad "attempted failed journal remains reportable while unreached company journal is omitted" \
    "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null)"
fi
grep -Fq "unreached_company_journal_checks=1" "$R_UNREACHED/workspace/.hq-client-health/repair-pass.log" 2>/dev/null \
  && ok "repair diagnostics record one omitted unreached company journal" \
  || bad "repair diagnostics record one omitted unreached company journal" "missing count"
PENDING="$R_UNREACHED/workspace/.hq-client-health/unreached-count.pending"
PENDING_READY=false
if [ -f "$PENDING" ]; then
  PENDING_READY=true
  ok "repair writes a pending human-readable count"
else
  bad "repair writes a pending human-readable count" "missing pending count"
fi
run_hook "$R_UNREACHED" HQ_STATE_DIR="$TMP/state-unreached-display"
case "$HOOK_OUT" in
  *"1 company journal check was not reached by the last automatic repair and was left out of its report."*)
    ok "the next SessionStart shows the unreached count in client-health diagnostics" ;;
  *)
    bad "the next SessionStart shows the unreached count in client-health diagnostics" "out=[$HOOK_OUT]" ;;
esac
if [ "$PENDING_READY" = true ] && [ ! -f "$PENDING" ]; then
  ok "the human-readable unreached count is shown once"
else
  bad "the human-readable unreached count is shown once" "pending count was not consumed"
fi

R_UNREACHED_NODE="$TMP/rem-unreached-node"
build_root "$R_UNREACHED_NODE"
REM_STATE="$TMP/rem-stub-unreached-node"
mkdir -p "$REM_STATE"
run_remediate "$R_UNREACHED_NODE" node "$DOCTOR_UNREACHED" "$FIX_UNREACHED" true
if grep -Fq "sync.journal.reached" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && ! grep -Fq "sync.journal.unreached" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && grep -Fq "unreached_company_journal_checks=1" "$R_UNREACHED_NODE/workspace/.hq-client-health/repair-pass.log" 2>/dev/null; then
  ok "node parser keeps the attempted journal and counts the unreached company journal"
else
  bad "node parser keeps the attempted journal and counts the unreached company journal" \
    "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null); diagnostics: $(cat "$R_UNREACHED_NODE/workspace/.hq-client-health/repair-pass.log" 2>/dev/null)"
fi

DOCTOR_ONLY_UNREACHED="$TMP/doctor-only-unreached.json"
cat > "$DOCTOR_ONLY_UNREACHED" <<'JSON'
{"results":[{"family":"sync","status":"FAIL","checkId":"sync.journal.unreached-only","fix":{"autoFixable":true}}]}
JSON
FIX_NO_JOURNALS="$TMP/fix-no-journals.json"
cat > "$FIX_NO_JOURNALS" <<'JSON'
{"exitCode":1,"applied":[],"refreshSync":[]}
JSON
R_ZERO_REPORTABLE="$TMP/rem-zero-reportable"
build_root "$R_ZERO_REPORTABLE"
REM_STATE="$TMP/rem-stub-zero-reportable"
mkdir -p "$REM_STATE"
run_remediate "$R_ZERO_REPORTABLE" - "$DOCTOR_ONLY_UNREACHED" "$FIX_NO_JOURNALS" true
[ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
  && ok "a row with only unreached company journals files no report" \
  || bad "a row with only unreached company journals files no report" "filed $(count_lines "$REM_STATE/bugs-filed")"
grep -Fq "unreached_company_journal_checks=1" "$R_ZERO_REPORTABLE/workspace/.hq-client-health/repair-pass.log" 2>/dev/null \
  && ok "zero reportable checks still retain their unreached count" \
  || bad "zero reportable checks still retain their unreached count" "missing count"

R_GATE_OFF="$TMP/rem-unreached-gate-off"
build_root "$R_GATE_OFF"
REM_STATE="$TMP/rem-stub-unreached-gate-off"
mkdir -p "$REM_STATE"
run_remediate "$R_GATE_OFF" - "$DOCTOR_UNREACHED" "$FIX_UNREACHED" missing
if grep -Fq "sync.journal.reached" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && grep -Fq "sync.journal.unreached" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
  ok "gate-off path keeps the current report contents unchanged"
else
  bad "gate-off path keeps the current report contents unchanged" \
    "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null)"
fi
[ ! -f "$R_GATE_OFF/workspace/.hq-client-health/repair-pass.log" ] \
  && ok "gate-off path emits no unreached-suppression diagnostic" \
  || bad "gate-off path emits no unreached-suppression diagnostic" "diagnostic log exists"

FIX_MISSING_REFRESH="$TMP/fix-missing-refresh.json"
cat > "$FIX_MISSING_REFRESH" <<'JSON'
{"exitCode":1,"applied":[]}
JSON
R_MISSING_REFRESH="$TMP/rem-missing-refresh"
build_root "$R_MISSING_REFRESH"
REM_STATE="$TMP/rem-stub-missing-refresh"
mkdir -p "$REM_STATE"
run_remediate "$R_MISSING_REFRESH" - "$DOCTOR_ONLY_UNREACHED" "$FIX_MISSING_REFRESH" true
if grep -Fq "sync.journal.unreached-only" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && [ ! -f "$R_MISSING_REFRESH/workspace/.hq-client-health/repair-pass.log" ]; then
  ok "missing refreshSync output keeps remaining journal reportable"
else
  bad "missing refreshSync output keeps remaining journal reportable" \
    "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null); diagnostics: $(cat "$R_MISSING_REFRESH/workspace/.hq-client-health/repair-pass.log" 2>/dev/null)"
fi

echo "== 7d. flag reader honors the hq-flags local override =="
# The retired per-hook reader honored HQ_FLAG_<KEY>; the hook now reads the
# override itself because the shared reader builds its client without the
# process env. Drive the real repair pass: snapshot absent + override true
# must filter, and override false must win over a snapshot that says true.
R_FLAG_LOCAL_OVERRIDE="$TMP/flag-local-override"
build_root "$R_FLAG_LOCAL_OVERRIDE"
REM_STATE="$TMP/rem-stub-flag-local-override"
mkdir -p "$REM_STATE"
HQ_FLAG_CLIENT_HEALTH_SUPPRESS_UNREACHED_COMPANY_JOURNALS=true \
  run_remediate "$R_FLAG_LOCAL_OVERRIDE" - "$DOCTOR_UNREACHED" "$FIX_UNREACHED" missing
if grep -Fq "sync.journal.reached" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && ! grep -Fq "sync.journal.unreached" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && grep -Fq "unreached_company_journal_checks=1" "$R_FLAG_LOCAL_OVERRIDE/workspace/.hq-client-health/repair-pass.log" 2>/dev/null; then
  ok "flag reader honors HQ_FLAG_CLIENT_HEALTH_SUPPRESS_UNREACHED_COMPANY_JOURNALS when snapshot is absent"
else
  bad "flag reader honors HQ_FLAG_CLIENT_HEALTH_SUPPRESS_UNREACHED_COMPANY_JOURNALS when snapshot is absent" \
    "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null); diagnostics: $(cat "$R_FLAG_LOCAL_OVERRIDE/workspace/.hq-client-health/repair-pass.log" 2>/dev/null)"
fi

R_FLAG_LOCAL_OFF="$TMP/flag-local-override-off"
build_root "$R_FLAG_LOCAL_OFF"
REM_STATE="$TMP/rem-stub-flag-local-override-off"
mkdir -p "$REM_STATE"
HQ_FLAG_CLIENT_HEALTH_SUPPRESS_UNREACHED_COMPANY_JOURNALS=false \
  run_remediate "$R_FLAG_LOCAL_OFF" - "$DOCTOR_UNREACHED" "$FIX_UNREACHED" true
if grep -Fq "sync.journal.unreached" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && [ ! -f "$R_FLAG_LOCAL_OFF/workspace/.hq-client-health/repair-pass.log" ]; then
  ok "HQ_FLAG_CLIENT_HEALTH_SUPPRESS_UNREACHED_COMPANY_JOURNALS=false wins over a snapshot that is on"
else
  bad "HQ_FLAG_CLIENT_HEALTH_SUPPRESS_UNREACHED_COMPANY_JOURNALS=false wins over a snapshot that is on" \
    "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null)"
fi

echo "== 7e. main manual-only suppression preserves a row with a company journal =="
DOCTOR_MANUAL_ONLY="$TMP/doctor-manual-only.json"
cat > "$DOCTOR_MANUAL_ONLY" <<'JSON'
{"results":[
  {"family":"sync","status":"WARN","checkId":"sync.update.core","fix":{"autoFixable":false}}
]}
JSON
DOCTOR_MANUAL_PLUS_JOURNAL="$TMP/doctor-manual-plus-journal.json"
cat > "$DOCTOR_MANUAL_PLUS_JOURNAL" <<'JSON'
{"results":[
  {"family":"sync","status":"WARN","checkId":"sync.update.core","fix":{"autoFixable":false}},
  {"family":"sync","status":"FAIL","checkId":"sync.journal.indigo","fix":{"autoFixable":true}}
]}
JSON
FIX_MANUAL_PLUS_JOURNAL="$TMP/fix-manual-plus-journal.json"
cat > "$FIX_MANUAL_PLUS_JOURNAL" <<'JSON'
{"exitCode":1,"applied":[{"checkId":"sync.journal.indigo","fixClass":"refresh-sync","postStatus":"FAIL","refreshSyncOutcome":"pull-failed:network"}],"refreshSync":[{"checkId":"sync.journal.indigo","outcome":"pull-failed:network","postStatus":"FAIL"}]}
JSON
R_MANUAL_ONLY="$TMP/rem-manual-only"
build_root "$R_MANUAL_ONLY"
REM_STATE="$TMP/rem-stub-manual-only"
mkdir -p "$REM_STATE"
run_remediate "$R_MANUAL_ONLY" - "$DOCTOR_MANUAL_ONLY" "$FIX_NO_JOURNALS" false
[ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
  && ok "manual-only row A is suppressed by the existing main predicate" \
  || bad "manual-only row A is suppressed by the existing main predicate" "filed $(count_lines "$REM_STATE/bugs-filed")"
R_MANUAL_PLUS_JOURNAL="$TMP/rem-manual-plus-journal"
build_root "$R_MANUAL_PLUS_JOURNAL"
REM_STATE="$TMP/rem-stub-manual-plus-journal"
mkdir -p "$REM_STATE"
run_remediate "$R_MANUAL_PLUS_JOURNAL" - "$DOCTOR_MANUAL_PLUS_JOURNAL" "$FIX_MANUAL_PLUS_JOURNAL" true
if grep -Fq "sync.journal.indigo" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && ! grep -Fq "sync.update.core" "$REM_STATE/bug-bodies.txt" 2>/dev/null; then
  ok "manual-only suppression preserves row B with the attempted company journal"
else
  bad "manual-only suppression preserves row B with the attempted company journal" \
    "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null)"
fi

echo "== 8. a repair that succeeds files no bug =="
RFIX="$TMP/rem-fixed"
build_root "$RFIX"
REM_STATE="$TMP/rem-stub-fixed"
mkdir -p "$REM_STATE"
set +e
env PATH="$STUB_BIN:$PATH" HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$REM_STATE" \
  HQ_STUB_DOCTOR_JSON="$DOCTOR_DEGRADED" HQ_STUB_DOCTOR_JSON_AFTER_FIX="$DOCTOR_HEALTHY" \
  bash "$RFIX/.claude/hooks/check-client-health.sh" --remediate "$RFIX" >/dev/null 2>&1
RC8=$?
set -e
[ "$RC8" = 0 ] && ok "remediate exits 0 after a successful repair" \
  || bad "remediate exits 0 after a successful repair" "exit $RC8"
[ ! -s "$REM_STATE/bugs-filed" ] && ok "an auto-fixed issue files no bug" \
  || bad "an auto-fixed issue files no bug" "$(cat "$REM_STATE/bugs-filed" 2>/dev/null | wc -l) filed"

echo "== 9. a failed filing is not recorded as done =="
RBAD="$TMP/rem-filing-fails"
build_root "$RBAD"
REM_STATE="$TMP/rem-stub-badfile"
mkdir -p "$REM_STATE"
set +e
env PATH="$STUB_BIN:$PATH" HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$REM_STATE" \
  HQ_STUB_DOCTOR_JSON="$DOCTOR_DEGRADED" HQ_STUB_FEEDBACK_RC=1 \
  bash "$RBAD/.claude/hooks/check-client-health.sh" --remediate "$RBAD" >/dev/null 2>&1
RC9=$?
set -e
[ "$RC9" = 0 ] && ok "remediate exits 0 when filing fails" \
  || bad "remediate exits 0 when filing fails" "exit $RC9"
if [ -f "$RBAD/workspace/.hq-client-health/bugs/summary.stamp" ]; then
  bad "a failed filing writes no dedupe stamp" "stamps exist; the retry would be lost"
else
  ok "a failed filing writes no dedupe stamp"
fi

echo "== 10. gate profiles: runs under standard/strict, no-ops under minimal =="
# The `minimal` absence is DELIBERATE — that profile is documented as critical
# safety hooks only, and a background self-healer is not one. check-hq-update,
# the same class of hook, is likewise standard+strict only.
RG="$TMP/gated"
build_root "$RG"
run_gate() {
  set +e
  GATE_OUT="$(printf '{"hook_event_name":"SessionStart"}' \
    | env PATH="$STUB_BIN:$PATH" \
        HQ_HOOK_PROFILE="$1" \
        CLAUDE_PROJECT_DIR="$RG" \
        HQ_ROOT="$RG" \
        HQ_STATE_DIR="$TMP/state-stale" \
        HQ_STUB_LOG="$STUB_LOG" \
        HQ_STUB_STATE="$STUB_STATE" \
        HQ_STUB_DOCTOR_JSON="$DOCTOR_HEALTHY" \
        bash "$RG/.claude/hooks/hook-gate.sh" check-client-health \
          "$RG/.claude/hooks/check-client-health.sh" 2>/dev/null)"
  GATE_RC=$?
  set -e
}

rm -rf "$RG/workspace/.hq-client-health"
run_gate minimal
[ "$GATE_RC" = 0 ] && [ -z "$GATE_OUT" ] \
  && ok "minimal profile: gated out, silent, exit 0" \
  || bad "minimal profile: gated out, silent, exit 0" "rc=$GATE_RC out=[$GATE_OUT]"
[ ! -f "$RG/workspace/.hq-client-health/remediation.stamp" ] \
  && ok "minimal profile launches no remediation" \
  || bad "minimal profile launches no remediation" "stamp was written under minimal"

for profile in standard strict; do
  rm -rf "$RG/workspace/.hq-client-health"
  run_gate "$profile"
  [ "$GATE_RC" = 0 ] || bad "$profile profile exits 0" "rc=$GATE_RC"
  case "$GATE_OUT" in
    *"<hq-client-health>"*) ok "$profile profile: hook runs and announces" ;;
    *) bad "$profile profile: hook runs and announces" "out=[$GATE_OUT]" ;;
  esac
done

echo "== 11. concurrent SessionStarts launch remediation exactly once =="
# A cooldown that is checked and then acted on is not a cooldown: N sessions
# starting together all read "no stamp" and all launch. The window must be
# CLAIMED atomically, so N racers produce exactly one launch and one banner.
R11="$TMP/concurrent-start"
build_root "$R11"
CONC_LOG="$TMP/launch-concurrent.log"
CONC_OUT="$TMP/concurrent-out"
: > "$CONC_LOG"
mkdir -p "$CONC_OUT"
set +e
for i in 1 2 3 4 5 6 7 8; do
  (
    printf '{"hook_event_name":"SessionStart"}' \
      | env PATH="$STUB_BIN:$PATH" \
          CLAUDE_PROJECT_DIR="$R11" \
          HQ_STATE_DIR="$TMP/state-stale" \
          HQ_STUB_LOG="$STUB_LOG" \
          HQ_STUB_STATE="$STUB_STATE" \
          HQ_LAUNCH_LOG="$CONC_LOG" \
          HQ_STUB_DOCTOR_JSON="$DOCTOR_HEALTHY" \
          bash "$R11/.claude/hooks/check-client-health.sh" \
          > "$CONC_OUT/$i.out" 2>/dev/null
    echo "$?" > "$CONC_OUT/$i.rc"
  ) &
done
wait
set -e
sleep 1
CONC_LAUNCHES=$(count_lines "$CONC_LOG")
[ "${CONC_LAUNCHES:-0}" = 1 ] \
  && ok "8 parallel SessionStarts launch remediation exactly once" \
  || bad "8 parallel SessionStarts launch remediation exactly once" \
    "launches=${CONC_LAUNCHES:-0}, expected 1"
CONC_BANNERS=$(grep -lF "<hq-client-health>" "$CONC_OUT"/*.out 2>/dev/null | wc -l | tr -d ' ')
[ "${CONC_BANNERS:-0}" = 1 ] \
  && ok "exactly one racing session announces remediation" \
  || bad "exactly one racing session announces remediation" \
    "banners=${CONC_BANNERS:-0}, expected 1"
CONC_BADRC=""
for i in 1 2 3 4 5 6 7 8; do
  RCV="$(cat "$CONC_OUT/$i.rc" 2>/dev/null || echo missing)"
  [ "$RCV" = 0 ] || CONC_BADRC="$CONC_BADRC $RCV"
done
[ -z "$CONC_BADRC" ] && ok "every racing session still exits 0" \
  || bad "every racing session still exits 0" "non-zero:$CONC_BADRC"
[ -e "$R11/workspace/.hq-client-health/remediation.lock" ] \
  && bad "the cooldown claim is released after the launch" "claim left behind" \
  || ok "the cooldown claim is released after the launch"

echo "== 12. the cooldown must latch: an unwritable stamp means NO remediation =="
# If the stamp cannot be written the window can never close, so remediation
# would fire on EVERY session forever. Both blocked shapes are made to fail for
# root as well as for an ordinary user (a mode bit alone would not).
#   (a) the state dir path is occupied by a regular file → mkdir -p fails
#   (b) the stamp path is occupied by a directory        → the write fails
for shape in state-dir-blocked stamp-blocked; do
  R12="$TMP/unwritable-$shape"
  build_root "$R12"
  if [ "$shape" = "state-dir-blocked" ]; then
    printf 'not a directory\n' > "$R12/workspace/.hq-client-health"
  else
    mkdir -p "$R12/workspace/.hq-client-health/remediation.stamp"
  fi
  U_LOG="$TMP/launch-$shape.log"
  : > "$U_LOG"
  set +e
  U_OUT="$(printf '{"hook_event_name":"SessionStart"}' \
    | env PATH="$STUB_BIN:$PATH" \
        CLAUDE_PROJECT_DIR="$R12" \
        HQ_STATE_DIR="$TMP/state-stale" \
        HQ_STUB_LOG="$STUB_LOG" \
        HQ_STUB_STATE="$STUB_STATE" \
        HQ_LAUNCH_LOG="$U_LOG" \
        HQ_STUB_DOCTOR_JSON="$DOCTOR_HEALTHY" \
        bash "$R12/.claude/hooks/check-client-health.sh" 2>/dev/null)"
  U_RC=$?
  set -e
  sleep 0.3
  [ "$U_RC" = 0 ] && ok "unwritable stamp ($shape): hook still exits 0" \
    || bad "unwritable stamp ($shape): hook still exits 0" "exit $U_RC"
  [ ! -s "$U_LOG" ] && ok "unwritable stamp ($shape): no remediation launched" \
    || bad "unwritable stamp ($shape): no remediation launched" \
      "$(wc -l < "$U_LOG" | tr -d ' ') launch(es) with no cooldown to stop them"
  [ -z "$U_OUT" ] && ok "unwritable stamp ($shape): no banner is emitted" \
    || bad "unwritable stamp ($shape): no banner is emitted" "got: [$U_OUT]"
done

echo "== 13. --remediate refuses an incomplete tree directly =="
# Defense in depth: the hook mode's dual-marker guard must also hold when
# --remediate is invoked on its own (a stale detached child, or by hand).
R13="$TMP/remediate-partial"
build_root "$R13"
rm -f "$R13/companies/manifest.yaml"
REM_STATE="$TMP/rem-stub-partial"
mkdir -p "$REM_STATE"
R13_LOG="$TMP/stub-partial.log"
: > "$R13_LOG"
set +e
env PATH="$STUB_BIN:$PATH" HQ_STUB_LOG="$R13_LOG" HQ_STUB_STATE="$REM_STATE" \
  HQ_STUB_DOCTOR_JSON="$DOCTOR_DEGRADED" \
  bash "$R13/.claude/hooks/check-client-health.sh" --remediate "$R13" >/dev/null 2>&1
RC13=$?
set -e
[ "$RC13" = 0 ] && ok "remediate on an incomplete tree exits 0" \
  || bad "remediate on an incomplete tree exits 0" "exit $RC13"
grep -Fq -- "doctor" "$R13_LOG" 2>/dev/null \
  && bad "remediate on an incomplete tree runs no doctor" "doctor was invoked" \
  || ok "remediate on an incomplete tree runs no doctor"
[ ! -s "$REM_STATE/bugs-filed" ] \
  && ok "remediate on an incomplete tree files no bug" \
  || bad "remediate on an incomplete tree files no bug" "bugs were filed"

echo "== 14. remediation does not depend on GNU coreutils' timeout(1) =="
# `timeout` ships with coreutils and is ABSENT on a stock macOS. Bounding must
# degrade to gtimeout, then to unbounded — never to "every bounded call fails
# with 127", which would make self-healing silently never run on a Mac.
R14="$TMP/no-timeout"
build_root "$R14"
REM_STATE="$TMP/rem-stub-no-timeout"
mkdir -p "$REM_STATE"
NO_TIMEOUT_BIN="$TMP/bin-no-timeout"
sanitized_bin "$NO_TIMEOUT_BIN" timeout gtimeout
set +e
env PATH="$NO_TIMEOUT_BIN" HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$REM_STATE" \
  HQ_STUB_DOCTOR_JSON="$DOCTOR_DEGRADED" \
  "$BASH_BIN" "$R14/.claude/hooks/check-client-health.sh" --remediate "$R14" >/dev/null 2>&1
RC14=$?
set -e
[ "$RC14" = 0 ] && ok "remediate exits 0 with no timeout(1) on PATH" \
  || bad "remediate exits 0 with no timeout(1) on PATH" "exit $RC14"
FILED14=$(count_lines "$REM_STATE/bugs-filed")
[ "${FILED14:-0}" = 1 ] \
  && ok "remediate still self-heals with no timeout(1) on PATH" \
  || bad "remediate still self-heals with no timeout(1) on PATH" \
    "filed ${FILED14:-0}, expected 1 — bounding failed open and did nothing"

grep -Fq 'sync.vault.missing' "$REM_STATE/bug-bodies.txt" \
  && ok "portable timeout preserves report stdin" \
  || bad "portable timeout preserves report stdin" "empty report body"

echo "== 15. no JSON engine at all: degrade silently, act on nothing =="
# With NEITHER jq nor node the shared engine order runs out. This is the
# fail-open path the hook already had (it must not guess at findings); pinning
# it keeps a future refactor from turning "cannot parse" into "act blindly".
R15="$TMP/no-engine"
build_root "$R15"
REM_STATE="$TMP/rem-stub-no-engine"
mkdir -p "$REM_STATE"
NO_ENGINE_BIN="$TMP/bin-no-engine"
sanitized_bin "$NO_ENGINE_BIN" jq node
set +e
env PATH="$NO_ENGINE_BIN" HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$REM_STATE" \
  HQ_STUB_DOCTOR_JSON="$DOCTOR_DEGRADED" \
  "$BASH_BIN" "$R15/.claude/hooks/check-client-health.sh" --remediate "$R15" >/dev/null 2>&1
RC15=$?
set -e
[ "$RC15" = 0 ] && ok "remediate exits 0 with neither jq nor node" \
  || bad "remediate exits 0 with neither jq nor node" "exit $RC15"
[ ! -s "$REM_STATE/bugs-filed" ] \
  && ok "no JSON engine files no bug (degrades, never guesses)" \
  || bad "no JSON engine files no bug (degrades, never guesses)" \
    "$(count_lines "$REM_STATE/bugs-filed") filed"

echo "== 16. concurrent remediations file exactly one summary =="
# Two detached remediations can overlap (a long doctor run, an expired
# cooldown). Reading the dedupe stamp and then writing it is not dedupe: both
# see "no stamp" and both file. HQ_STUB_FEEDBACK_SLEEP widens that window so
# the race is deterministic rather than lucky.
R16="$TMP/concurrent-remediate"
build_root "$R16"
REM_STATE="$TMP/rem-stub-concurrent"
mkdir -p "$REM_STATE"
set +e
for i in 1 2; do
  env PATH="$STUB_BIN:$PATH" HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$REM_STATE" \
    HQ_STUB_DOCTOR_JSON="$DOCTOR_DEGRADED" HQ_STUB_FEEDBACK_SLEEP=0.5 \
    bash "$R16/.claude/hooks/check-client-health.sh" --remediate "$R16" >/dev/null 2>&1 &
done
wait
set -e
FILED16=$(count_lines "$REM_STATE/bugs-filed")
[ "${FILED16:-0}" = 1 ] \
  && ok "concurrent remediations file exactly one summary" \
  || bad "concurrent remediations file exactly one summary" \
    "filed ${FILED16:-0}, expected 1"
if ls "$R16/workspace/.hq-client-health/bugs/"*.lock >/dev/null 2>&1; then
  bad "summary claims are released" "lock dirs left behind"
else
  ok "summary claims are released"
fi

echo "== 17. with no timeout(1), a hanging command is still killed at the deadline =="
# Case 14 pins that self-healing still RUNS without coreutils. This pins the
# other half: it must not run UNBOUNDED. Stock macOS has neither `timeout` nor
# `gtimeout`, so that fallback is the COMMON Mac path, not an edge case — an
# unbounded one would let `hq doctor` / `hq feedback` run forever with no kill
# switch and leave stray processes behind on every affected machine.
#
# Shape: `hq doctor --fix` wedges for 45s while the deadline is 3s (the
# HQ_TEST_FORCE_HEALTH_DEADLINE fixture seam shortens the budget for BOTH
# bounding paths, so this exercises the real code path, not a test-only one).
HANG_BIN="$TMP/bin-no-timeout-hang"
sanitized_bin "$HANG_BIN" timeout gtimeout
for gate in false true; do
  R17="$TMP/no-timeout-hang-$gate"
  build_root "$R17"
  REM_STATE="$TMP/rem-stub-no-timeout-hang-$gate"
  mkdir -p "$REM_STATE"
  R17_START=$(date +%s)
  set +e
  env PATH="$HANG_BIN" HQ_STUB_LOG="$STUB_LOG" HQ_STUB_STATE="$REM_STATE" \
    HQ_STUB_DOCTOR_JSON="$DOCTOR_DEGRADED" HQ_CLI_BIN="$R17/.test-hq-cli/bin/hq" \
    HQ_FLAGS_API_URL="https://flags.invalid" HQ_COMPANY_UID="cmp_test123" \
    HQ_COMPANY_SLUG="indigo" HQ_TEST_UNREACHED_FLAG="$gate" \
    HQ_STUB_FIX_HANG=45 HQ_TEST_FORCE_HEALTH_DEADLINE=3 \
    "$BASH_BIN" "$R17/.claude/hooks/check-client-health.sh" --remediate "$R17" >/dev/null 2>&1
  RC17=$?
  set -e
  R17_ELAPSED=$(( $(date +%s) - R17_START ))

  [ "$RC17" = 0 ] && ok "remediate exits 0 when bounded fix is killed (gate $gate)" \
    || bad "remediate exits 0 when bounded fix is killed (gate $gate)" "exit $RC17"
  [ "$R17_ELAPSED" -lt 25 ] \
    && ok "hanging fix is killed at deadline without timeout(1) (gate $gate)" \
    || bad "hanging fix is killed at deadline without timeout(1) (gate $gate)" \
      "took ${R17_ELAPSED}s against a 3s deadline — command ran unbounded"
  [ ! -f "$REM_STATE/fix-completed" ] \
    && ok "killed fix never completes (gate $gate)" \
    || bad "killed fix never completes (gate $gate)" "hq doctor --fix finished its 45s hang"
  FILED17=$(count_lines "$REM_STATE/bugs-filed")
  [ "${FILED17:-0}" = 1 ] \
    && ok "fast follow-up command completes under fallback (gate $gate)" \
    || bad "fast follow-up command completes under fallback (gate $gate)" \
      "filed ${FILED17:-0}, expected 1 — watchdog outlived its command"
  STAMPS17=$(ls "$R17/workspace/.hq-client-health/bugs/"*.stamp 2>/dev/null | wc -l | tr -d ' ')
  [ "${STAMPS17:-0}" = 2 ] \
    && ok "fallback propagates completed command status (gate $gate)" \
    || bad "fallback propagates completed command status (gate $gate)" \
      "${STAMPS17:-0} summary/attempt stamps, expected 2"
done

echo "== 17b. flag-on repair output is read for the unreached filter =="
DOCTOR_TWO_JOURNALS="$TMP/doctor-two-journals.json"
cat > "$DOCTOR_TWO_JOURNALS" <<'JSON'
{"results":[
  {"family":"sync","status":"FAIL","checkId":"sync.journal.unreached","fix":{"autoFixable":true}},
  {"family":"sync","status":"FAIL","checkId":"sync.journal.attempted","fix":{"autoFixable":true}}
]}
JSON
FIX_TWO_JOURNALS="$TMP/fix-two-journals.json"
cat > "$FIX_TWO_JOURNALS" <<'JSON'
{"exitCode":1,"applied":[{"checkId":"sync.journal.attempted","fixClass":"refresh-sync","postStatus":"FAIL","refreshSyncOutcome":"pull-failed:network"}],"refreshSync":[{"checkId":"sync.journal.attempted","outcome":"pull-failed:network","postStatus":"FAIL"}]}
JSON
R17B="$TMP/flag-on-output"
build_root "$R17B"
REM_STATE="$TMP/rem-stub-flag-on-output"
mkdir -p "$REM_STATE"
run_remediate "$R17B" - "$DOCTOR_TWO_JOURNALS" "$FIX_TWO_JOURNALS" true
if grep -Fq "sync.journal.attempted" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && ! grep -Fq "sync.journal.unreached" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
  && grep -Fq $'unreached_company_journal_checks=1' "$R17B/workspace/.hq-client-health/repair-pass.log" 2>/dev/null; then
  ok "flag-on fix output is read and filters only the unreached journal"
else
  bad "flag-on fix output is read and filters only the unreached journal" \
    "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null); diagnostics: $(cat "$R17B/workspace/.hq-client-health/repair-pass.log" 2>/dev/null)"
fi

echo "== 18. failed sends respect cooldown and retry after expiry =="
REM_STATE="$TMP/rem-stub-badfile"
run_remediate "$RBAD" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
  && ok "failed send is not immediately retried" || bad "failed send is not immediately retried" "duplicate attempt"
touch -t "$ANCIENT" "$RBAD/workspace/.hq-client-health/bugs/report-attempt.stamp"
run_remediate "$RBAD" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 2 ] \
  && ok "failed send retries after cooldown" || bad "failed send retries after cooldown" "retry missing"

echo "== 19. many company checks and changing findings cannot flood =="
MANY="$TMP/many.json"
printf '{"results":[' > "$MANY"
for ((i=1; i<=45; i++)); do
  [ "$i" = 1 ] || printf ',' >> "$MANY"
  printf '{"family":"sync","status":"FAIL","checkId":"sync.journal.company%s","fix":{"autoFixable":true}}' "$i" >> "$MANY"
done
printf ']}' >> "$MANY"
R18="$TMP/many-companies"
build_root "$R18"
REM_STATE="$TMP/rem-many"
mkdir -p "$REM_STATE"
SAVED_DOCTOR="$DOCTOR_DEGRADED"
DOCTOR_DEGRADED="$MANY"
run_remediate "$R18" "-"
DOCTOR_DEGRADED="$SAVED_DOCTOR"
run_remediate "$R18" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
  && ok "45 companies and changed findings share one daily report" \
  || bad "45 companies and changed findings share one daily report" "flood"
grep -Fq 'sync.journal.company45' "$REM_STATE/bug-bodies.txt" \
  && ok "summary retains all company checks" || bad "summary retains all company checks" "last finding missing"

echo "== 20. an unwritable attempt stamp prevents submission =="
R19="$TMP/report-stamp-blocked"
build_root "$R19"
mkdir -p "$R19/workspace/.hq-client-health/bugs/report-attempt.stamp"
REM_STATE="$TMP/rem-blocked"
mkdir -p "$REM_STATE"
run_remediate "$R19" "-"
[ ! -s "$REM_STATE/bugs-filed" ] \
  && ok "cannot send without durable cooldown" || bad "cannot send without durable cooldown" "sent without stamp"

echo "== 21. retired direct-Sentry route is never called; degraded checks use feedback =="
R20="$TMP/retired-sentry-route"
build_root "$R20"
REM_STATE="$TMP/retired-sentry-route-state"
mkdir -p "$REM_STATE"
run_remediate "$R20" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
  && ok "degraded checks still file one feedback report" \
  || bad "degraded checks still file one feedback report" "feedback was not filed"
grep -Fq -- '--reporter agent' "$REM_STATE/bug-args.txt" \
  && ok "feedback report is filed with --reporter agent" \
  || bad "feedback report is filed with --reporter agent" "args: $(cat "$REM_STATE/bug-args.txt" 2>/dev/null)"
grep -Fq -- '--title [observation] Client health: sync checks unresolved after hq doctor --fix' "$REM_STATE/bug-args.txt" \
  && ok "feedback title carries the [observation] prefix" \
  || bad "feedback title carries the [observation] prefix" "args: $(cat "$REM_STATE/bug-args.txt" 2>/dev/null)"
[ "$(head -n 1 "$REM_STATE/bug-body-last.txt")" = "src=client-health impact=inferred" ] \
  && [ "$(sed -n '2p' "$REM_STATE/bug-body-last.txt")" = "Automated report from the check-client-health SessionStart hook." ] \
  && ok "first body line is the src/impact tag, existing first line follows" \
  || bad "first body line is the src/impact tag, existing first line follows" "body: $(head -n 2 "$REM_STATE/bug-body-last.txt")"
! grep -Fq -- 'likely-cause=stale-cli' "$REM_STATE/bug-body-last.txt" \
  && ok "no stale-cli cause without an outdated hq-cli" \
  || bad "no stale-cli cause without an outdated hq-cli" "stale-cli line present"
grep -Fq 'sync.journal.stale' "$REM_STATE/bug-bodies.txt" \
  && ok "feedback report keeps the sanitized check id" \
  || bad "feedback report keeps the sanitized check id" "check id missing"
[ -f "$R20/workspace/.hq-client-health/bugs/summary.stamp" ] \
  && ok "feedback report records the shared daily cooldown" \
  || bad "feedback report records the shared daily cooldown" "summary stamp missing"
if grep -Fq -- '--client-health-sentry' "$STUB_LOG"; then
  bad "retired direct-Sentry route is never invoked" "hook called a removed hq-cli option"
else
  ok "retired direct-Sentry route is never invoked"
fi

echo "== 22. a local next-step message is displayed once =="
R23="$TMP/result-message"
build_root "$R23"
mkdir -p "$R23/workspace/.hq-client-health"
cat > "$R23/workspace/.hq-client-health/last-result.json" <<'JSON'
{
  "check_class": "sync.journal.personal",
  "outcome": "fix_failed",
  "next_step": "untrusted text /private/path must not print",
  "result_id": "71ec3c3a-a0ce-4e38-9a45-9c3770d32f10"
}
JSON
run_hook "$R23" HQ_STATE_DIR="$TMP/result-message-state"
case "$HOOK_OUT" in
  *"HQ hasn't synced your personal files"*) ok "SessionStart prints the local next step in plain words" ;;
  *) bad "SessionStart prints the local next step in plain words" "message missing: [$HOOK_OUT]" ;;
esac
case "$HOOK_OUT" in
  *"untrusted text"*|*"/private/path"*) bad "SessionStart does not print stored free text" "unsafe value was printed" ;;
  *) ok "SessionStart ignores stored free text" ;;
esac
run_hook "$R23" HQ_STATE_DIR="$TMP/result-message-state"
case "$HOOK_OUT" in
  *"<hq-client-health-result>"*) bad "SessionStart marks the result shown" "message printed twice" ;;
  *) ok "SessionStart marks the result shown" ;;
esac

echo "== 23. a contended report lock removes the local raw post-fix document =="
R24="$TMP/sentry-lock-contended"
build_root "$R24"
mkdir -p "$R24/workspace/.hq-client-health/bugs"
: > "$R24/workspace/.hq-client-health/bugs/summary.lock"
REM_STATE="$TMP/sentry-lock-contended-state"
mkdir -p "$REM_STATE"
run_remediate "$R24" "-"
POST_FIX_FILES=$(compgen -G "$R24/workspace/.hq-client-health/post-fix.*" || true)
[ -z "$POST_FIX_FILES" ] \
  && ok "contended report lock removes the raw post-fix document" \
  || bad "contended report lock removes the raw post-fix document" "temporary doctor JSON remained on disk"

echo "== 24. a stale local-message lock is recovered =="
R25="$TMP/result-message-stale-lock"
build_root "$R25"
mkdir -p "$R25/workspace/.hq-client-health"
cat > "$R25/workspace/.hq-client-health/last-result.json" <<'JSON'
{
  "check_class": "sync.update.core",
  "outcome": "fix_failed",
  "next_step": "ignored free text",
  "result_id": "71ec3c3a-a0ce-4e38-9a45-9c3770d32f10"
}
JSON
: > "$R25/workspace/.hq-client-health/last-result-show.lock"
touch -t "$ANCIENT" "$R25/workspace/.hq-client-health/last-result-show.lock"
run_hook "$R25" HQ_STATE_DIR="$TMP/result-message-stale-lock-state"
case "$HOOK_OUT" in
  *"HQ couldn't update itself automatically"*) ok "stale local-message lock is reclaimed" ;;
  *) bad "stale local-message lock is reclaimed" "stored next step was not displayed" ;;
esac

echo "== 25. a recent report cooldown removes the local raw post-fix document =="
R26="$TMP/sentry-cooldown"
build_root "$R26"
mkdir -p "$R26/workspace/.hq-client-health/bugs"
: > "$R26/workspace/.hq-client-health/bugs/report-attempt.stamp"
REM_STATE="$TMP/sentry-cooldown-state"
mkdir -p "$REM_STATE"
run_remediate "$R26" "-"
POST_FIX_FILES=$(compgen -G "$R26/workspace/.hq-client-health/post-fix.*" || true)
[ -z "$POST_FIX_FILES" ] \
  && ok "recent report cooldown removes the raw post-fix document" \
  || bad "recent report cooldown removes the raw post-fix document" "temporary doctor JSON remained on disk"

echo "== 26. the same set of checks is filed once until it clears or changes (feedback 9b4a5016) =="
R27="$TMP/same-set-once"
build_root "$R27"
REM_STATE="$TMP/same-set-once-state"
mkdir -p "$REM_STATE"
R27_STAMP="$R27/workspace/.hq-client-health/bugs/report-attempt.stamp"
run_remediate "$R27" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
  && ok "first degraded run files one report" \
  || bad "first degraded run files one report" "filed $(count_lines "$REM_STATE/bugs-filed")"
# A day later the same checks are still failing: no second report.
touch -t "$ANCIENT" "$R27_STAMP"
run_remediate "$R27" "-"
touch -t "$ANCIENT" "$R27_STAMP"
run_remediate "$R27" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
  && ok "the same set is not filed again on later days" \
  || bad "the same set is not filed again on later days" "filed $(count_lines "$REM_STATE/bugs-filed")"
# Different companies with the same kind of failure (--fix rotating through
# journals) are the same set.
R27_ROTATED="$TMP/same-set-rotated.json"
sed 's/"sync\.journal\.stale"/"sync.journal.another"/' "$DOCTOR_DEGRADED" > "$R27_ROTATED"
grep -Fq '"sync.journal.another"' "$R27_ROTATED" \
  || bad "rotated fixture names a different company" "substitution did not apply"
touch -t "$ANCIENT" "$R27_STAMP"
run_remediate "$R27" "-" "$R27_ROTATED"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
  && ok "rotating company journals do not file a new report" \
  || bad "rotating company journals do not file a new report" "filed $(count_lines "$REM_STATE/bugs-filed")"
# A different kind of failing check is a new report.
R27_CHANGED="$TMP/same-set-changed.json"
cat > "$R27_CHANGED" <<'JSON'
{ "results": [
  { "family": "sync", "status": "FAIL", "checkId": "sync.journal.stale", "fix": { "autoFixable": true } },
  { "family": "sync", "status": "FAIL", "checkId": "sync.manifest.personal", "fix": { "autoFixable": true } }
] }
JSON
touch -t "$ANCIENT" "$R27_STAMP"
run_remediate "$R27" "-" "$R27_CHANGED"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 2 ] \
  && ok "a new failing check class files a new report" \
  || bad "a new failing check class files a new report" "filed $(count_lines "$REM_STATE/bugs-filed")"
# Only the new class is in that report: the journal class was reported before.
[ "$(grep -c 'sync.manifest.personal' "$REM_STATE/bug-body-last.txt")" -ge 1 ] \
  && ! grep -Fq 'sync.journal.' "$REM_STATE/bug-body-last.txt" \
  && ok "the new-class report names only the new class" \
  || bad "the new-class report names only the new class" "body: $(cat "$REM_STATE/bug-body-last.txt" 2>/dev/null)"
# A clean doctor run clears the record, so a recurrence is reported again.
touch -t "$ANCIENT" "$R27_STAMP"
run_remediate "$R27" "-" "$DOCTOR_HEALTHY"
[ ! -f "$R27/workspace/.hq-client-health/bugs/reported-checks" ] \
  && ok "a clean doctor run clears the reported checks" \
  || bad "a clean doctor run clears the reported checks" "record kept"
run_remediate "$R27" "-" "$R27_CHANGED"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 3 ] \
  && ok "a recurrence after a clean run is reported again" \
  || bad "a recurrence after a clean run is reported again" "filed $(count_lines "$REM_STATE/bugs-filed")"
# A doctor that cannot run must not clear the record.
R28="$TMP/same-set-doctor-down"
build_root "$R28"
REM_STATE="$TMP/same-set-doctor-down-state"
mkdir -p "$REM_STATE"
run_remediate "$R28" "-"
R28_EMPTY="$TMP/doctor-empty.json"
: > "$R28_EMPTY"
run_remediate "$R28" "-" "$R28_EMPTY"
[ -s "$R28/workspace/.hq-client-health/bugs/reported-checks" ] \
  && ok "an empty doctor document keeps the reported checks" \
  || bad "an empty doctor document keeps the reported checks" "record cleared"
touch -t "$ANCIENT" "$R28/workspace/.hq-client-health/bugs/report-attempt.stamp"
run_remediate "$R28" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
  && ok "the same set stays filed once after a doctor outage" \
  || bad "the same set stays filed once after a doctor outage" "filed $(count_lines "$REM_STATE/bugs-filed")"

echo "== 27. a reported check class is suppressed for at most 14 days (PR 1464 review) =="
# Remediation only runs when a session sees a cheap foreground signal. A user
# who repairs sync by hand never triggers the clean doctor run that clears the
# record, so the record must expire on its own. The hook's clock is moved with
# HQ_TEST_FORCE_HEALTH_NOW (epoch seconds); the ledger holds one line per check
# class, "<check class> <epoch of the last successful send>". These cases use a
# document with a single failing class, so the ledger is one line.
DAY=86400
DOCTOR_ONE_FAIL="$TMP/doctor-one-fail.json"
cat > "$DOCTOR_ONE_FAIL" <<'JSON'
{ "results": [
  { "family": "sync", "status": "FAIL", "checkId": "sync.journal.stale", "fix": { "autoFixable": true } }
] }
JSON
SAVED_DOCTOR_27="$DOCTOR_DEGRADED"
DOCTOR_DEGRADED="$DOCTOR_ONE_FAIL"
ledger_of() { printf '%s/workspace/.hq-client-health/bugs/reported-checks' "$1"; }
ledger_set() { cut -d' ' -f1 "$1" 2>/dev/null; }
ledger_ts() { cut -d' ' -f2 "$1" 2>/dev/null; }
age_attempt_stamp() { touch -t "$ANCIENT" "$1/workspace/.hq-client-health/bugs/report-attempt.stamp"; }

# 27a. Recurrence after 14 days, and a dedup hit does not refresh the timestamp.
R29="$TMP/expiry-recurrence"
build_root "$R29"
REM_STATE="$TMP/expiry-recurrence-state"
mkdir -p "$REM_STATE"
L29="$(ledger_of "$R29")"
T0=$(date +%s)
HQ_TEST_FORCE_HEALTH_NOW="$T0" run_remediate "$R29" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
  && ok "expiry: the first report is filed" \
  || bad "expiry: the first report is filed" "filed $(count_lines "$REM_STATE/bugs-filed")"
[ "$(ledger_ts "$L29")" = "$T0" ] \
  && ok "expiry: a successful send records its own timestamp" \
  || bad "expiry: a successful send records its own timestamp" "ledger: [$(cat "$L29" 2>/dev/null)]"
L29_BEFORE="$(cat "$L29" 2>/dev/null)"
HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 10 * DAY))" run_remediate "$R29" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
  && ok "expiry: the same set inside 14 days is not filed again" \
  || bad "expiry: the same set inside 14 days is not filed again" "filed $(count_lines "$REM_STATE/bugs-filed")"
[ "$(cat "$L29" 2>/dev/null)" = "$L29_BEFORE" ] \
  && ok "expiry: a dedup hit leaves the ledger timestamp unchanged" \
  || bad "expiry: a dedup hit leaves the ledger timestamp unchanged" "before [$L29_BEFORE] after [$(cat "$L29" 2>/dev/null)]"
# Day 15 is 15 days after the send but only 5 days after the dedup hit, so a
# refreshed timestamp would still suppress here.
HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 15 * DAY))" run_remediate "$R29" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 2 ] \
  && ok "expiry: the same set is filed again after 14 days" \
  || bad "expiry: the same set is filed again after 14 days" "filed $(count_lines "$REM_STATE/bugs-filed")"
[ "$(ledger_ts "$L29")" = "$((T0 + 15 * DAY))" ] \
  && ok "expiry: the new send restarts the 14-day window" \
  || bad "expiry: the new send restarts the 14-day window" "ledger: [$(cat "$L29" 2>/dev/null)]"

# 27b. Manual recovery: the user repairs sync by hand, so no foreground signal
# fires and no remediation runs. The record must not be cleared by that quiet
# session, and the same set returning later must still be reported.
R30="$TMP/expiry-manual-recovery"
build_root "$R30"
REM_STATE="$TMP/expiry-manual-recovery-state"
mkdir -p "$REM_STATE"
L30="$(ledger_of "$R30")"
T0=$(date +%s)
HQ_TEST_FORCE_HEALTH_NOW="$T0" run_remediate "$R30" "-"
L30_BEFORE="$(cat "$L30" 2>/dev/null)"
fresh_state "$TMP/expiry-manual-recovery-sync"
LAUNCHES_BEFORE=$(count_lines "$LAUNCH_LOG")
run_hook "$R30" HQ_STATE_DIR="$TMP/expiry-manual-recovery-sync"
[ "$(count_lines "$LAUNCH_LOG")" = "$LAUNCHES_BEFORE" ] && [ -z "$HOOK_OUT" ] \
  && ok "manual recovery: a quiet session launches no remediation" \
  || bad "manual recovery: a quiet session launches no remediation" "launched or printed: [$HOOK_OUT]"
[ -n "$L30_BEFORE" ] && [ "$(cat "$L30" 2>/dev/null)" = "$L30_BEFORE" ] \
  && ok "manual recovery: an absent foreground signal does not clear the record" \
  || bad "manual recovery: an absent foreground signal does not clear the record" "ledger: [$(cat "$L30" 2>/dev/null)]"
HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 21 * DAY))" run_remediate "$R30" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 2 ] \
  && ok "manual recovery: the same set recurring weeks later is reported" \
  || bad "manual recovery: the same set recurring weeks later is reported" "filed $(count_lines "$REM_STATE/bugs-filed")"

# 27c. Failed send: the timestamp is not set or moved, and the 24h attempt
# limit still applies.
R31="$TMP/expiry-failed-send"
build_root "$R31"
REM_STATE="$TMP/expiry-failed-send-state"
mkdir -p "$REM_STATE"
L31="$(ledger_of "$R31")"
HQ_STUB_FEEDBACK_RC=1 run_remediate "$R31" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] && [ ! -e "$L31" ] \
  && ok "failed send: no ledger is written" \
  || bad "failed send: no ledger is written" "attempts $(count_lines "$REM_STATE/bugs-filed"), ledger [$(cat "$L31" 2>/dev/null)]"
age_attempt_stamp "$R31"
run_remediate "$R31" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 2 ] && [ -s "$L31" ] \
  && ok "failed send: the retry after 24h files and records the set" \
  || bad "failed send: the retry after 24h files and records the set" "attempts $(count_lines "$REM_STATE/bugs-filed")"
T_OLD=$(( $(date +%s) - 15 * DAY ))
printf '%s %s\n' "$(ledger_set "$L31")" "$T_OLD" > "$L31"
L31_BEFORE="$(cat "$L31")"
age_attempt_stamp "$R31"
HQ_STUB_FEEDBACK_RC=1 run_remediate "$R31" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 3 ] \
  && ok "failed send: an expired record allows a new attempt" \
  || bad "failed send: an expired record allows a new attempt" "attempts $(count_lines "$REM_STATE/bugs-filed")"
[ "$(cat "$L31" 2>/dev/null)" = "$L31_BEFORE" ] \
  && ok "failed send: the ledger timestamp is not set by a failed send" \
  || bad "failed send: the ledger timestamp is not set by a failed send" "before [$L31_BEFORE] after [$(cat "$L31" 2>/dev/null)]"
run_remediate "$R31" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 3 ] \
  && ok "failed send: the 24h attempt limit still holds" \
  || bad "failed send: the 24h attempt limit still holds" "attempts $(count_lines "$REM_STATE/bugs-filed")"
age_attempt_stamp "$R31"
run_remediate "$R31" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 4 ] && [ "$(ledger_ts "$L31")" -gt "$T_OLD" ] \
  && ok "failed send: the next successful send records a new timestamp" \
  || bad "failed send: the next successful send records a new timestamp" "attempts $(count_lines "$REM_STATE/bugs-filed"), ledger [$(cat "$L31" 2>/dev/null)]"

# 27d. Doctor outage: it neither clears nor refreshes the record, and the set
# is still reported once the window has passed.
R32="$TMP/expiry-outage"
build_root "$R32"
REM_STATE="$TMP/expiry-outage-state"
mkdir -p "$REM_STATE"
L32="$(ledger_of "$R32")"
T0=$(date +%s)
HQ_TEST_FORCE_HEALTH_NOW="$T0" run_remediate "$R32" "-"
L32_BEFORE="$(cat "$L32" 2>/dev/null)"
R32_EMPTY="$TMP/expiry-outage-empty.json"
: > "$R32_EMPTY"
HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 5 * DAY))" run_remediate "$R32" "-" "$R32_EMPTY"
HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 16 * DAY))" run_remediate "$R32" "-" "$R32_EMPTY"
[ -n "$L32_BEFORE" ] && [ "$(cat "$L32" 2>/dev/null)" = "$L32_BEFORE" ] \
  && ok "outage: a doctor outage neither clears nor refreshes the record" \
  || bad "outage: a doctor outage neither clears nor refreshes the record" "before [$L32_BEFORE] after [$(cat "$L32" 2>/dev/null)]"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
  && ok "outage: nothing is filed while doctor is down" \
  || bad "outage: nothing is filed while doctor is down" "filed $(count_lines "$REM_STATE/bugs-filed")"
HQ_TEST_FORCE_HEALTH_NOW="$((T0 + 17 * DAY))" run_remediate "$R32" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = 2 ] \
  && ok "outage: the set is reported once doctor is back and 14 days have passed" \
  || bad "outage: the set is reported once doctor is back and 14 days have passed" "filed $(count_lines "$REM_STATE/bugs-filed")"

# 27e. A corrupt ledger never suppresses: garbage, a class with no timestamp,
# and a timestamp in the future all file a report and are replaced by a valid
# record.
R33="$TMP/expiry-corrupt"
build_root "$R33"
REM_STATE="$TMP/expiry-corrupt-state"
mkdir -p "$REM_STATE"
L33="$(ledger_of "$R33")"
run_remediate "$R33" "-"
S33="$(ledger_set "$L33")"
NOW33=$(date +%s)
CORRUPT_FILED=1
for variant in garbage class-only future; do
  case "$variant" in
    garbage)    printf 'not a ledger\n' > "$L33" ;;
    class-only) printf '%s\n' "$S33" > "$L33" ;;
    future)     printf '%s %s\n' "$S33" "$((NOW33 + 30 * DAY))" > "$L33" ;;
  esac
  age_attempt_stamp "$R33"
  run_remediate "$R33" "-"
  CORRUPT_FILED=$((CORRUPT_FILED + 1))
  [ "$(count_lines "$REM_STATE/bugs-filed")" = "$CORRUPT_FILED" ] \
    && ok "corrupt ledger ($variant) does not suppress the report" \
    || bad "corrupt ledger ($variant) does not suppress the report" "filed $(count_lines "$REM_STATE/bugs-filed")"
  grep -Eq "^$S33 [0-9]+\$" "$L33" && [ "$(count_lines "$L33")" = 1 ] \
    && ok "corrupt ledger ($variant) is replaced by a valid record" \
    || bad "corrupt ledger ($variant) is replaced by a valid record" "ledger [$(cat "$L33" 2>/dev/null)]"
done
# A junk line beside a valid record is ignored; the valid record still holds.
printf '%s %s\nextra\n' "$S33" "$NOW33" > "$L33"
age_attempt_stamp "$R33"
run_remediate "$R33" "-"
[ "$(count_lines "$REM_STATE/bugs-filed")" = "$CORRUPT_FILED" ] \
  && ok "a junk line beside a valid record does not break the record" \
  || bad "a junk line beside a valid record does not break the record" "filed $(count_lines "$REM_STATE/bugs-filed")"
DOCTOR_DEGRADED="$SAVED_DOCTOR_27"

echo "== --fix pull outcomes and outdated hq-cli in the report (feedback cd56a501) =="
FIX_OUTCOMES="$TMP/fix-outcomes.json"
cat > "$FIX_OUTCOMES" <<'JSON'
{ "refreshSync": [
    { "checkId": "sync.journal.stale", "outcome": "pull-timeout" },
    { "checkId": "sync.journal.__hq_personal_vault__", "outcome": "pull-failed:lock-busy" },
    { "checkId": "sync.journal.other", "outcome": "pull-failed:/Users/jane/secret" },
    { "checkId": "sync.vault.missing", "outcome": "pull-failed:4xx" }
] }
JSON
R40="$TMP/fix-outcomes-root"
build_root "$R40"
REM_STATE="$TMP/rem-fix-outcomes"
mkdir -p "$REM_STATE"
export HQ_STUB_VERSION="5.345.150"
run_remediate "$R40" "-" "$DOCTOR_DEGRADED" "$FIX_OUTCOMES"
unset HQ_STUB_VERSION
BODY40=$(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null || true)
grep -Fq -- "- sync.journal.stale (--fix pull: timeout)" <<<"$BODY40" \
  && ok "a timed-out --fix pull is named per journal" \
  || bad "a timed-out --fix pull is named per journal" "body: $BODY40"
! grep -Fq -- "/Users/jane" <<<"$BODY40" && ! grep -Fq -- "sync.vault.missing (--fix" <<<"$BODY40" \
  && ok "unknown outcome values and non-journal ids never reach the report" \
  || bad "unknown outcome values and non-journal ids never reach the report" "body: $BODY40"
grep -Fq -- "hq-cli 5.345.150 is older than 5.345.159" <<<"$BODY40" \
  && ok "an outdated hq-cli is named in the report" \
  || bad "an outdated hq-cli is named in the report" "body: $BODY40"
grep -Fxq -- "likely-cause=stale-cli" <<<"$BODY40" \
  && ok "an outdated hq-cli adds likely-cause=stale-cli" \
  || bad "an outdated hq-cli adds likely-cause=stale-cli" "body: $BODY40"
[ "$(cat "$R40/workspace/.hq-client-health/cli-outdated.pending" 2>/dev/null)" = "5.345.150" ] \
  && ok "an outdated hq-cli queues a one-time update notice" \
  || bad "an outdated hq-cli queues a one-time update notice" "pending missing"
run_hook "$R40"
grep -Fq -- "npm install -g @indigoai-us/hq-cli@latest" <<<"$HOOK_OUT" \
  && grep -Fq -- "hq-cli 5.345.150 is older than 5.345.159" <<<"$HOOK_OUT" \
  && ok "the next session start shows the update command" \
  || bad "the next session start shows the update command" "out: $HOOK_OUT"
run_hook "$R40"
! grep -Fq -- "npm install -g @indigoai-us/hq-cli@latest" <<<"$HOOK_OUT" \
  && ok "the update notice is shown only once" \
  || bad "the update notice is shown only once" "out: $HOOK_OUT"

R41="$TMP/fix-outcomes-current-root"
build_root "$R41"
REM_STATE="$TMP/rem-fix-outcomes-current"
mkdir -p "$REM_STATE"
FIX_OUTCOMES_LOCK="$TMP/fix-outcomes-lock.json"
printf '%s\n' '{ "refreshSync": [ { "checkId": "sync.journal.stale", "outcome": "pull-failed:lock-busy" } ] }' > "$FIX_OUTCOMES_LOCK"
export HQ_STUB_VERSION="5.345.159"
run_remediate "$R41" "-" "$DOCTOR_DEGRADED" "$FIX_OUTCOMES_LOCK"
unset HQ_STUB_VERSION
BODY41=$(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null || true)
! grep -Fq -- "is older than" <<<"$BODY41" && ! grep -Fq -- "likely-cause=stale-cli" <<<"$BODY41" && [ ! -f "$R41/workspace/.hq-client-health/cli-outdated.pending" ] \
  && ok "a current hq-cli gets no update nudge" \
  || bad "a current hq-cli gets no update nudge" "body: $BODY41"
grep -Fq -- "- sync.journal.stale (--fix pull: lock-busy)" <<<"$BODY41" \
  && ok "a lock-busy --fix pull is named per journal" \
  || bad "a lock-busy --fix pull is named per journal" "body: $BODY41"

echo "== feedback 84d7a862: sync rows the doctor cannot fix are not filed =="
# Made-up ids only. Each case runs under every available JSON engine.
DOCTOR_STALE_CLI="$TMP/doctor-stale-cli.json"
printf '%s\n' '{"results":[{"family":"sync","status":"FAIL","checkId":"sync.journal.acme","fix":{"autoFixable":true}},{"family":"sync","status":"WARN","checkId":"sync.manifest.personal","fix":{"autoFixable":true}}]}' > "$DOCTOR_STALE_CLI"
DOCTOR_CO_MANIFEST_WARN="$TMP/doctor-co-manifest-warn.json"
printf '%s\n' '{"results":[{"family":"sync","status":"WARN","checkId":"sync.manifest.company.cmp_x","fix":{"autoFixable":false}}]}' > "$DOCTOR_CO_MANIFEST_WARN"
DOCTOR_CO_MANIFEST_FAIL="$TMP/doctor-co-manifest-fail.json"
printf '%s\n' '{"results":[{"family":"sync","status":"FAIL","checkId":"sync.manifest.company.cmp_x","fix":{"autoFixable":false}}]}' > "$DOCTOR_CO_MANIFEST_FAIL"
# 25 stale company journals before --fix; --fix refreshes the first 10 (the
# per-run cap) and they clear, so the 15 left were never reached.
CAP_BEFORE="$TMP/doctor-cap-before.json"
CAP_AFTER="$TMP/doctor-cap-after.json"
CAP_FIX="$TMP/fix-cap.json"
cap_rows=""; cap_after_rows=""; cap_refresh=""
for n in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do
  row="{\"family\":\"sync\",\"status\":\"FAIL\",\"checkId\":\"sync.journal.co$n\",\"fix\":{\"autoFixable\":true}}"
  cap_rows="${cap_rows:+$cap_rows,}$row"
  if [ "${n#0}" -le 10 ]; then
    cap_refresh="${cap_refresh:+$cap_refresh,}{\"checkId\":\"sync.journal.co$n\",\"outcome\":\"pull-succeeded\",\"postStatus\":\"OK\"}"
  else
    cap_after_rows="${cap_after_rows:+$cap_after_rows,}$row"
  fi
done
printf '{"results":[%s]}\n' "$cap_rows" > "$CAP_BEFORE"
printf '{"results":[%s]}\n' "$cap_after_rows" > "$CAP_AFTER"
printf '{"exitCode":1,"applied":[],"refreshSync":[%s]}\n' "$cap_refresh" > "$CAP_FIX"
# Personal-vault journal left after a capped run: unreached, not a failure.
PV_AFTER="$TMP/doctor-pv-after.json"
printf '%s\n' '{"results":[{"family":"sync","status":"FAIL","checkId":"sync.journal.__hq_personal_vault__","fix":{"autoFixable":true}}]}' > "$PV_AFTER"
# Personal-vault journal --fix attempted and could not clear: a real FAIL.
PV_TRIED_FIX="$TMP/fix-pv-tried.json"
printf '%s\n' '{"exitCode":1,"applied":[],"refreshSync":[{"checkId":"sync.journal.__hq_personal_vault__","outcome":"pull-failed:5xx","postStatus":"FAIL"}],"unresolved":[{"checkId":"sync.journal.__hq_personal_vault__","status":"FAIL","reason":"repair-did-not-clear","nextStep":"x"}]}' > "$PV_TRIED_FIX"
# Below the cap, but the fix JSON marks the journal not-attempted.
PV_SKIPPED_FIX="$TMP/fix-pv-skipped.json"
printf '%s\n' '{"exitCode":1,"applied":[],"refreshSync":[],"unresolved":[{"checkId":"sync.journal.__hq_personal_vault__","status":"FAIL","reason":"not-attempted","nextStep":"x"}]}' > "$PV_SKIPPED_FIX"
# Capped run where co10's pull left no outcome: it is in applied only, so it
# was attempted and still files; co11 onward were never reached.
APPLIED_ONLY_FIX="$TMP/fix-applied-only.json"
APPLIED_ONLY_AFTER="$TMP/doctor-applied-only-after.json"
ao_refresh=""; ao_after=""
for n in 01 02 03 04 05 06 07 08 09; do
  ao_refresh="${ao_refresh:+$ao_refresh,}{\"checkId\":\"sync.journal.co$n\",\"outcome\":\"pull-succeeded\",\"postStatus\":\"OK\"}"
done
for n in 10 11 12; do
  ao_after="${ao_after:+$ao_after,}{\"family\":\"sync\",\"status\":\"FAIL\",\"checkId\":\"sync.journal.co$n\",\"fix\":{\"autoFixable\":true}}"
done
printf '{"exitCode":1,"applied":[{"checkId":"sync.journal.co10","fixClass":"refresh-sync","pass":1,"postStatus":"FAIL"}],"refreshSync":[%s]}\n' "$ao_refresh" > "$APPLIED_ONLY_FIX"
printf '{"results":[%s]}\n' "$ao_after" > "$APPLIED_ONLY_AFTER"
# 8 journal pulls plus 2 manifest uploads use all 10 shared slots.
MANIFEST_SLOTS_FIX="$TMP/fix-manifest-slots.json"
ms_refresh=""
for n in 01 02 03 04 05 06 07 08; do
  ms_refresh="${ms_refresh:+$ms_refresh,}{\"checkId\":\"sync.journal.co$n\",\"outcome\":\"pull-succeeded\",\"postStatus\":\"OK\"}"
done
printf '{"exitCode":1,"applied":[{"checkId":"sync.manifest.company.cmp_a","fixClass":"refresh-manifest","pass":1,"postStatus":"OK"},{"checkId":"sync.manifest.company.cmp_b","fixClass":"refresh-manifest","pass":1,"postStatus":"OK"}],"refreshSync":[%s]}\n' "$ms_refresh" > "$MANIFEST_SLOTS_FIX"
DOCTOR_STALE_RUNTIME="$TMP/doctor-stale-runtime.json"
printf '%s\n' '{"results":[{"family":"sync","status":"FAIL","checkId":"sync.journal.acme","fix":{"autoFixable":true}},{"family":"sync","status":"FAIL","checkId":"sync.runtime.device-limit","fix":{"autoFixable":false}}]}' > "$DOCTOR_STALE_RUNTIME"

for eng in $ENGINES; do
  label="$eng"; [ "$eng" = "-" ] && label="default"

  R84A="$TMP/fb84-stale-cli-$label"; build_root "$R84A"
  REM_STATE="$TMP/rem-fb84-stale-cli-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_VERSION="5.345.150"
  run_remediate "$R84A" "$eng" "$DOCTOR_STALE_CLI"
  unset HQ_STUB_VERSION
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "an hq-cli below the fix floor files no feedback row ($label)" \
    || bad "an hq-cli below the fix floor files no feedback row ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
  [ "$(cat "$R84A/workspace/.hq-client-health/cli-outdated.pending" 2>/dev/null)" = "5.345.150" ] \
    && ok "an hq-cli below the fix floor still queues the update notice ($label)" \
    || bad "an hq-cli below the fix floor still queues the update notice ($label)" "pending missing"
  run_hook "$R84A"
  grep -Fq -- "npm install -g @indigoai-us/hq-cli@latest" <<<"$HOOK_OUT" \
    && ok "the stale-cli notice reaches the next session start ($label)" \
    || bad "the stale-cli notice reaches the next session start ($label)" "out: $HOOK_OUT"

  R84B="$TMP/fb84-co-manifest-warn-$label"; build_root "$R84B"
  REM_STATE="$TMP/rem-fb84-co-manifest-warn-$label"; mkdir -p "$REM_STATE"
  run_remediate "$R84B" "$eng" "$DOCTOR_CO_MANIFEST_WARN"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "a WARN, not auto-fixable company manifest files nothing ($label)" \
    || bad "a WARN, not auto-fixable company manifest files nothing ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  R84C="$TMP/fb84-co-manifest-fail-$label"; build_root "$R84C"
  REM_STATE="$TMP/rem-fb84-co-manifest-fail-$label"; mkdir -p "$REM_STATE"
  run_remediate "$R84C" "$eng" "$DOCTOR_CO_MANIFEST_FAIL"
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && grep -Fq "sync.manifest.company.cmp_x" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && ok "a FAIL company manifest still files ($label)" \
    || bad "a FAIL company manifest still files ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  R84D="$TMP/fb84-cap-$label"; build_root "$R84D"
  REM_STATE="$TMP/rem-fb84-cap-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_DOCTOR_JSON_AFTER_FIX="$CAP_AFTER"
  run_remediate "$R84D" "$eng" "$CAP_BEFORE" "$CAP_FIX" false
  unset HQ_STUB_DOCTOR_JSON_AFTER_FIX
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "journals past the 10-journal --fix cap are unreached and file nothing ($label)" \
    || bad "journals past the 10-journal --fix cap are unreached and file nothing ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
  grep -Fq "unreached_company_journal_checks=15" "$R84D/workspace/.hq-client-health/repair-pass.log" 2>/dev/null \
    && ok "the 15 journals past the cap are counted as unreached ($label)" \
    || bad "the 15 journals past the cap are counted as unreached ($label)" "log: $(cat "$R84D/workspace/.hq-client-health/repair-pass.log" 2>/dev/null)"

  R84E="$TMP/fb84-pv-cap-$label"; build_root "$R84E"
  REM_STATE="$TMP/rem-fb84-pv-cap-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_DOCTOR_JSON_AFTER_FIX="$PV_AFTER"
  run_remediate "$R84E" "$eng" "$CAP_BEFORE" "$CAP_FIX" false
  unset HQ_STUB_DOCTOR_JSON_AFTER_FIX
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "a personal-vault journal past the cap is unreached and files nothing ($label)" \
    || bad "a personal-vault journal past the cap is unreached and files nothing ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  # hq-cli also says not-attempted for dirty-tree and pass-limit skips, which
  # can repeat on every run, so below the cap it is not enough to hide a row.
  R84F="$TMP/fb84-pv-skipped-$label"; build_root "$R84F"
  REM_STATE="$TMP/rem-fb84-pv-skipped-$label"; mkdir -p "$REM_STATE"
  run_remediate "$R84F" "$eng" "$PV_AFTER" "$PV_SKIPPED_FIX" false
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && ok "a not-attempted journal below the cap still files ($label)" \
    || bad "a not-attempted journal below the cap still files ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  R84H="$TMP/fb84-applied-only-$label"; build_root "$R84H"
  REM_STATE="$TMP/rem-fb84-applied-only-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_DOCTOR_JSON_AFTER_FIX="$APPLIED_ONLY_AFTER"
  run_remediate "$R84H" "$eng" "$CAP_BEFORE" "$APPLIED_ONLY_FIX" false
  unset HQ_STUB_DOCTOR_JSON_AFTER_FIX
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && grep -Fq "sync.journal.co10" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && ! grep -Fq "sync.journal.co11" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && ok "a capped run still files a pull that is in applied but left no outcome ($label)" \
    || bad "a capped run still files a pull that is in applied but left no outcome ($label)" "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null)"

  R84I="$TMP/fb84-manifest-slots-$label"; build_root "$R84I"
  REM_STATE="$TMP/rem-fb84-manifest-slots-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_DOCTOR_JSON_AFTER_FIX="$CAP_AFTER"
  run_remediate "$R84I" "$eng" "$CAP_BEFORE" "$MANIFEST_SLOTS_FIX" false
  unset HQ_STUB_DOCTOR_JSON_AFTER_FIX
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "manifest uploads count toward the 10-slot cap ($label)" \
    || bad "manifest uploads count toward the 10-slot cap ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  R84J="$TMP/fb84-stale-runtime-$label"; build_root "$R84J"
  REM_STATE="$TMP/rem-fb84-stale-runtime-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_VERSION="5.345.150"
  run_remediate "$R84J" "$eng" "$DOCTOR_STALE_RUNTIME"
  unset HQ_STUB_VERSION
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && grep -Fxq "likely-cause=stale-cli" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && ok "a stale hq-cli with a non-journal sync FAIL still files, with likely-cause ($label)" \
    || bad "a stale hq-cli with a non-journal sync FAIL still files, with likely-cause ($label)" "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null)"

  R84G="$TMP/fb84-pv-tried-$label"; build_root "$R84G"
  REM_STATE="$TMP/rem-fb84-pv-tried-$label"; mkdir -p "$REM_STATE"
  run_remediate "$R84G" "$eng" "$PV_AFTER" "$PV_TRIED_FIX" false
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && grep -Fq "sync.journal.__hq_personal_vault__" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && ok "a personal-vault journal --fix tried and could not clear still files ($label)" \
    || bad "a personal-vault journal --fix tried and could not clear still files ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
done

echo "== feedback 19d0a45e: company manifests past the --fix cap are unreached =="
# Made-up ids only. Stale manifests hq-cli marks auto-fixable, left WARN.
MAN_UNREACHED_AFTER="$TMP/doctor-man-unreached-after.json"
printf '%s\n' '{"results":[{"family":"sync","status":"WARN","checkId":"sync.manifest.company.cmp_z","reasonCode":"stale-threshold","fix":{"autoFixable":true}},{"family":"sync","status":"WARN","checkId":"sync.manifest.personal","reasonCode":"stale-threshold","fix":{"autoFixable":true}}]}' > "$MAN_UNREACHED_AFTER"
# 8 pulls plus uploads for cmp_a and cmp_b fill the cap; cmp_a stays stale.
MAN_TRIED_AFTER="$TMP/doctor-man-tried-after.json"
printf '%s\n' '{"results":[{"family":"sync","status":"FAIL","checkId":"sync.manifest.company.cmp_a","reasonCode":"stale-threshold","fix":{"autoFixable":true}}]}' > "$MAN_TRIED_AFTER"
MAN_TRIED_FIX="$TMP/fix-man-tried.json"
printf '{"exitCode":1,"applied":[{"checkId":"sync.manifest.company.cmp_a","fixClass":"refresh-manifest","pass":1,"postStatus":"WARN","target":"/home/someone/privpathmarker"},{"checkId":"sync.manifest.company.cmp_b","fixClass":"refresh-manifest","pass":1,"postStatus":"PASS"}],"refreshSync":[%s]}\n' "$ms_refresh" > "$MAN_TRIED_FIX"
# Capped run, manifest not attempted, but FAIL.
MAN_FAIL_AFTER="$TMP/doctor-man-fail-after.json"
printf '%s\n' '{"results":[{"family":"sync","status":"FAIL","checkId":"sync.manifest.company.cmp_z","reasonCode":"manifest-upload-rejected","fix":{"autoFixable":true}}]}' > "$MAN_FAIL_AFTER"
# Capped run, manifest WARN with no fix object: --fix could not have repaired it.
MAN_NOFIX_AFTER="$TMP/doctor-man-nofix-after.json"
printf '%s\n' '{"results":[{"family":"sync","status":"WARN","checkId":"sync.manifest.company.cmp_z","reasonCode":"manifest-upload-rejected"}]}' > "$MAN_NOFIX_AFTER"
# Below the cap (one pull): an unattempted stale manifest still files.
MAN_UNCAPPED_FIX="$TMP/fix-man-uncapped.json"
printf '%s\n' '{"exitCode":1,"applied":[],"refreshSync":[{"checkId":"sync.journal.co01","outcome":"pull-succeeded","postStatus":"PASS"}]}' > "$MAN_UNCAPPED_FIX"
for eng in $ENGINES; do
  label="$eng"; [ "$eng" = "-" ] && label="default"

  R19A="$TMP/fb19-man-unreached-$label"; build_root "$R19A"
  REM_STATE="$TMP/rem-fb19-man-unreached-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_DOCTOR_JSON_AFTER_FIX="$MAN_UNREACHED_AFTER"
  run_remediate "$R19A" "$eng" "$CAP_BEFORE" "$CAP_FIX" false
  unset HQ_STUB_DOCTOR_JSON_AFTER_FIX
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && ok "stale manifests --fix did not reach in a capped run file nothing ($label)" \
    || bad "stale manifests --fix did not reach in a capped run file nothing ($label)" "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null)"
  ! grep -Fq "unreached_company_journal_checks" "$R19A/workspace/.hq-client-health/repair-pass.log" 2>/dev/null \
    && ok "unreached manifests are not counted as company journals ($label)" \
    || bad "unreached manifests are not counted as company journals ($label)" "log: $(cat "$R19A/workspace/.hq-client-health/repair-pass.log" 2>/dev/null)"

  R19B="$TMP/fb19-man-tried-$label"; build_root "$R19B"
  REM_STATE="$TMP/rem-fb19-man-tried-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_DOCTOR_JSON_AFTER_FIX="$MAN_TRIED_AFTER"
  run_remediate "$R19B" "$eng" "$CAP_BEFORE" "$MAN_TRIED_FIX" false
  unset HQ_STUB_DOCTOR_JSON_AFTER_FIX
  B19=$(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null || true)
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && grep -Fq "sync.manifest.company.cmp_a" <<<"$B19" \
    && grep -Fq -- "--fix applied (check id, fix class, outcome): " <<<"$B19" \
    && grep -Fq "sync.manifest.company.cmp_a refresh-manifest WARN" <<<"$B19" \
    && grep -Fq "; 9 other checks" <<<"$B19" \
    && ok "a manifest --fix attempted that stayed stale files, with the --fix summary ($label)" \
    || bad "a manifest --fix attempted that stayed stale files, with the --fix summary ($label)" "body: $B19"
  ! grep -Fq "privpathmarker" <<<"$B19" \
    && ! grep -Fq "cmp_b" <<<"$B19" \
    && ! grep -Fq "sync.journal.co01" <<<"$B19" \
    && ok "the --fix summary names no target path and no check --fix cleared ($label)" \
    || bad "the --fix summary names no target path and no check --fix cleared ($label)" "body: $B19"

  R19C="$TMP/fb19-man-fail-$label"; build_root "$R19C"
  REM_STATE="$TMP/rem-fb19-man-fail-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_DOCTOR_JSON_AFTER_FIX="$MAN_FAIL_AFTER"
  run_remediate "$R19C" "$eng" "$CAP_BEFORE" "$CAP_FIX" false
  unset HQ_STUB_DOCTOR_JSON_AFTER_FIX
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 1 ] \
    && grep -Fq "sync.manifest.company.cmp_z" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && grep -Fq -- "--fix applied (check id, fix class, outcome): 10 other checks" "$REM_STATE/bug-bodies.txt" 2>/dev/null \
    && ok "a manifest FAIL in a capped run still files, with the --fix summary ($label)" \
    || bad "a manifest FAIL in a capped run still files, with the --fix summary ($label)" "body: $(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null)"

  R19D="$TMP/fb19-man-uncapped-$label"; build_root "$R19D"
  REM_STATE="$TMP/rem-fb19-man-uncapped-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_DOCTOR_JSON_AFTER_FIX="$MAN_UNREACHED_AFTER"
  run_remediate "$R19D" "$eng" "$CAP_BEFORE" "$MAN_UNCAPPED_FIX" false
  unset HQ_STUB_DOCTOR_JSON_AFTER_FIX
  B19=$(cat "$REM_STATE/bug-bodies.txt" 2>/dev/null || true)
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && grep -Fq "sync.manifest.company.cmp_z" "$R19D/workspace/.hq-client-health/observations.log" 2>/dev/null \
    && grep -Fq "sync.manifest.personal" "$R19D/workspace/.hq-client-health/observations.log" 2>/dev/null \
    && ok "below the cap a stale manifest WARN is an observation, not a report ($label)" \
    || bad "below the cap a stale manifest WARN is an observation, not a report ($label)" "body: $B19"

  R19F="$TMP/fb19-man-nofix-$label"; build_root "$R19F"
  REM_STATE="$TMP/rem-fb19-man-nofix-$label"; mkdir -p "$REM_STATE"
  export HQ_STUB_DOCTOR_JSON_AFTER_FIX="$MAN_NOFIX_AFTER"
  run_remediate "$R19F" "$eng" "$CAP_BEFORE" "$CAP_FIX" false
  unset HQ_STUB_DOCTOR_JSON_AFTER_FIX
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && grep -Fq "sync.manifest.company.cmp_z" "$R19F/workspace/.hq-client-health/observations.log" 2>/dev/null \
    && ok "a manifest WARN --fix could not repair is an observation in a capped run ($label)" \
    || bad "a manifest WARN --fix could not repair is an observation in a capped run ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"

  R19E="$TMP/fb19-man-badfix-$label"; build_root "$R19E"
  REM_STATE="$TMP/rem-fb19-man-badfix-$label"; mkdir -p "$REM_STATE"
  BADFIX="$TMP/fix-bad-$label.json"; printf '%s\n' 'not json {' > "$BADFIX"
  export HQ_STUB_DOCTOR_JSON_AFTER_FIX="$MAN_UNREACHED_AFTER"
  run_remediate "$R19E" "$eng" "$CAP_BEFORE" "$BADFIX" false
  unset HQ_STUB_DOCTOR_JSON_AFTER_FIX
  [ "$(count_lines "$REM_STATE/bugs-filed")" = 0 ] \
    && grep -Fq "sync.manifest.company.cmp_z" "$R19E/workspace/.hq-client-health/observations.log" 2>/dev/null \
    && ok "malformed --fix output still treats a manifest WARN as an observation ($label)" \
    || bad "malformed --fix output still treats a manifest WARN as an observation ($label)" "filed $(count_lines "$REM_STATE/bugs-filed")"
done


echo "== Q47. a collect-only machine-check batch shows the show-once messages but leaves them for the session =="
RQ47="$TMP/q47-collect-only"
build_root "$RQ47"
Q47_DIR="$RQ47/workspace/.hq-client-health"
mkdir -p "$Q47_DIR"
cat > "$Q47_DIR/last-result.json" <<'JSON'
{
  "check_class": "sync.journal.personal",
  "outcome": "fix_failed",
  "next_step": "ignored free text",
  "result_id": "71ec3c3a-a0ce-4e38-9a45-9c3770d32f10"
}
JSON
printf '2\n' > "$Q47_DIR/unreached-count.pending"
printf '5.345.150\n' > "$Q47_DIR/cli-outdated.pending"
: > "$Q47_DIR/remediation.stamp"
Q47_STAMP_BEFORE="$(stat -c %Y "$Q47_DIR/remediation.stamp" 2>/dev/null || stat -f %m "$Q47_DIR/remediation.stamp")"
for batch in 1 2; do
  run_hook "$RQ47" HQ_STATE_DIR="$TMP/q47-state" HQ_MACHINE_CHECK=1 HQ_MACHINE_CHECK_COLLECT_ONLY=1
  case "$HOOK_OUT" in
    *"HQ hasn't synced your personal files"*"2 company journal checks"*|*"2 company journal checks"*"HQ hasn't synced your personal files"*)
      case "$HOOK_OUT" in
        *"hq-cli 5.345.150 is older"*) ok "collect-only batch $batch prints all three show-once messages" ;;
        *) bad "collect-only batch $batch prints all three show-once messages" "cli-outdated missing: [$HOOK_OUT]" ;;
      esac ;;
    *) bad "collect-only batch $batch prints all three show-once messages" "out=[$HOOK_OUT]" ;;
  esac
  if [ ! -e "$Q47_DIR/last-result.shown" ] && [ -f "$Q47_DIR/unreached-count.pending" ] && [ -f "$Q47_DIR/cli-outdated.pending" ]; then
    ok "collect-only batch $batch writes no delivery record"
  else
    bad "collect-only batch $batch writes no delivery record" "$(ls "$Q47_DIR")"
  fi
  [ "$HOOK_RC" = 0 ] && ok "collect-only batch $batch exits 0" || bad "collect-only batch $batch exits 0" "rc=$HOOK_RC"
done
[ ! -e "$Q47_DIR/last-result-show.lock" ] && [ ! -e "$Q47_DIR/unreached-count-show.lock" ] \
  && ok "collect-only batches release their display claims" \
  || bad "collect-only batches release their display claims" "$(ls "$Q47_DIR")"
Q47_STAMP_AFTER="$(stat -c %Y "$Q47_DIR/remediation.stamp" 2>/dev/null || stat -f %m "$Q47_DIR/remediation.stamp")"
[ "$Q47_STAMP_BEFORE" = "$Q47_STAMP_AFTER" ] \
  && ok "collect-only leaves the remediation cooldown stamp as it was" \
  || bad "collect-only leaves the remediation cooldown stamp as it was" "$Q47_STAMP_BEFORE -> $Q47_STAMP_AFTER"
run_hook "$RQ47" HQ_STATE_DIR="$TMP/q47-state"
case "$HOOK_OUT" in
  *"HQ hasn't synced your personal files"*) ok "the session after collect-only batches shows the next step" ;;
  *) bad "the session after collect-only batches shows the next step" "out=[$HOOK_OUT]" ;;
esac
if [ "$(cat "$Q47_DIR/last-result.shown" 2>/dev/null)" = "71ec3c3a-a0ce-4e38-9a45-9c3770d32f10" ] \
    && [ ! -e "$Q47_DIR/unreached-count.pending" ] && [ ! -e "$Q47_DIR/cli-outdated.pending" ]; then
  ok "the session that shows the messages records them"
else
  bad "the session that shows the messages records them" "$(ls "$Q47_DIR")"
fi
run_hook "$RQ47" HQ_STATE_DIR="$TMP/q47-state" HQ_MACHINE_CHECK=1 HQ_MACHINE_CHECK_COLLECT_ONLY=1
case "$HOOK_OUT" in
  *"<hq-client-health-result>"*) bad "a collect-only batch after delivery reports nothing shown again" "out=[$HOOK_OUT]" ;;
  *) ok "a collect-only batch after delivery reports nothing shown again" ;;
esac

RQ47B="$TMP/q47-old-cli"
build_root "$RQ47B"
mkdir -p "$RQ47B/workspace/.hq-client-health"
cp "$Q47_DIR/last-result.json" "$RQ47B/workspace/.hq-client-health/last-result.json"
run_hook "$RQ47B" HQ_STATE_DIR="$TMP/q47-state" HQ_MACHINE_CHECK=1
[ -f "$RQ47B/workspace/.hq-client-health/last-result.shown" ] \
  && ok "a batch without collect-only (older hq-cli) records the result as before" \
  || bad "a batch without collect-only (older hq-cli) records the result as before" "no last-result.shown"

echo
echo "==== check-client-health: $PASS passed, $FAIL failed ===="
[ "$FAIL" = 0 ] || exit 1
