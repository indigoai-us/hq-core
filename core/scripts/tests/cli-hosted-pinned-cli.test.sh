#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRIPTS="$ROOT/core/scripts"
INSTALLER="$SCRIPTS/ci/install-pinned-hq-cli.sh"
GUARD="$SCRIPTS/check-cli-hosted.sh"
GENERATOR="$SCRIPTS/generate-forwarders.sh"
source "$SCRIPTS/lib/hq-cli-floor.sh"
TMP="$(mktemp -d /tmp/cli-hosted-pinned-cli.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

failures=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}
pass() { printf 'PASS: %s\n' "$1"; }

ACTUAL_CORE_FLOOR="$(awk -F '[:\"]' '$1 == "requiresHqCli" { gsub(/[[:space:]]/, "", $3); print $3 }' "$ROOT/core/core.yaml")"
if [ "$ACTUAL_CORE_FLOOR" = ">=5.345.331" ]; then
  pass 'core CLI floor includes native handoff, delegation, default-on native hook engine, conduct-runner-resolve, US-063 native guards, US-068 native deploy commands, and v17 Wave 1D native hooks (5.345.331)'
else
  fail "core CLI floor must be >=5.345.331 for native handoff, delegation, default-on native hook engine, conduct-runner-resolve, US-063 native guards, US-068 deploy, and v17 Wave 1D native hooks. Got $ACTUAL_CORE_FLOOR"
fi
POLICY_MIN_CLI="$(awk '
  /^  - path: core\/scripts\/policy-retire\.sh$/ { found=1; next }
  found && /^    min_cli:/ { print $2; exit }
' "$ROOT/core/scripts/cli-hosted.yaml")"
if [ -n "$POLICY_MIN_CLI" ] && awk -v actual="${ACTUAL_CORE_FLOOR#>=}" -v required="$POLICY_MIN_CLI" 'BEGIN {
  split(actual, a, "."); split(required, r, ".")
  for (i = 1; i <= 3; i++) {
    if ((a[i] + 0) > (r[i] + 0)) exit 0
    if ((a[i] + 0) < (r[i] + 0)) exit 1
  }
  exit 0
}'; then
  pass 'core CLI floor satisfies the forwarded policy minimum'
else
  fail "core CLI floor should be at least forwarded policy min_cli $POLICY_MIN_CLI: got $ACTUAL_CORE_FLOOR"
fi
if [ -n "$POLICY_MIN_CLI" ] && [ -n "$ACTUAL_CORE_FLOOR" ] && \
  [ "$(printf '%s\n%s\n' "${ACTUAL_CORE_FLOOR#>=}" "$POLICY_MIN_CLI" | sort -V | tail -1)" = "${ACTUAL_CORE_FLOOR#>=}" ]; then
  pass 'core CLI floor is at least the forwarded policy minimum'
else
  fail "core CLI floor should be at least forwarded policy min_cli $POLICY_MIN_CLI: got $ACTUAL_CORE_FLOOR"
fi
MOCK_BIN="$TMP/mock-bin"
MOCK_PREFIX="$TMP/global"
MOCK_NPM_ROOT="$MOCK_PREFIX/lib/node_modules"
mkdir -p "$MOCK_BIN" "$MOCK_PREFIX/bin" "$MOCK_NPM_ROOT/@indigoai-us/hq-cli"
cat > "$MOCK_BIN/npm" <<'NPM'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  "prefix -g") printf '%s\n' "${npm_config_prefix:-$MOCK_NPM_PREFIX}" ;;
  "root -g") printf '%s\n' "$MOCK_NPM_ROOT" ;;
  install\ -g\ *)
    printf '%s\n' "$*" >> "$MOCK_NPM_INSTALL_LOG"
    package="$3"
    installed_version="${package##*@}"
    if [ "$installed_version" = latest ]; then installed_version="${HQ_MOCK_VERSION:?}"; fi
    prefix="${npm_config_prefix:-$MOCK_NPM_PREFIX}"
    mkdir -p "$prefix/bin"
    cat > "$prefix/bin/hq" <<HQ
#!/usr/bin/env bash
if [ "\${1-}" = "--version" ]; then printf '%s\n' '$installed_version'; exit 0; fi
if [ "\${1-}" = "core" ] && [ "\${2-}" = "--help" ]; then exit 0; fi
exit 64
HQ
    chmod +x "$prefix/bin/hq"
    ;;
  *) printf 'unexpected npm arguments: %s\n' "$*" >&2; exit 64 ;;
esac
NPM
chmod +x "$MOCK_BIN/npm"

cat > "$MOCK_BIN/hq" <<'HQ'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1-}" = "--version" ]; then
  printf '%s\n' "${HQ_MOCK_VERSION:?}"
  exit 0
fi
if [ "${1-}" = "core" ] && [ "${2-}" = "--help" ]; then exit 0; fi
if [ "${1-}" = "core" ] && [ "${2-}" = "commands" ] && [ "${3-}" = "--json" ]; then
  # Mirrors the hq-pro version gate: when the server minimum is above the
  # installed CLI and the update check is on, hq self-updates, writes only to
  # stderr and exits 0.
  if [ "${HQ_MOCK_VERSION_GATE:-0}" = "1" ] && [ "${HQ_NO_UPDATE_CHECK:-}" != "1" ]; then
    printf 'hq-cli is below the minimum required version. Updated. Rerun your command.\n' >&2
    exit 0
  fi
  if [ "${HQ_MOCK_CATALOG_FAIL:-0}" = "1" ]; then
    printf 'unknown command\n' >&2
    exit 1
  fi
  cat "${HQ_MOCK_CATALOG_FILE:?}"
  exit 0
fi
printf 'unexpected hq arguments: %s\n' "$*" >&2
exit 64
HQ
chmod +x "$MOCK_BIN/hq"

INSTALL_ROOT="$TMP/install-root"
ROOT_PRECEDENCE_ROOT="$TMP/root-precedence-root"
mkdir -p "$ROOT_PRECEDENCE_ROOT/core/scripts/lib"
cp "$SCRIPTS/lib/cli-hosted-manifest.awk" "$ROOT_PRECEDENCE_ROOT/core/scripts/lib/cli-hosted-manifest.awk"
cp "$SCRIPTS/lib/forwarder.sh" "$ROOT_PRECEDENCE_ROOT/core/scripts/lib/forwarder.sh"
cat > "$ROOT_PRECEDENCE_ROOT/core/scripts/cli-hosted.yaml" <<'YAML'
entries:
  - path: core/scripts/derive-trigger-facts.sh
    command: derive-trigger-facts
    kind: generated
    root: live-project
    interpreter: bash
    min_cli: 5.341.3
    state: forwarded
    path_operands: none
    no_update_check: true
    stdin_closed: true
YAML
bash "$GENERATOR" --manifest "$ROOT_PRECEDENCE_ROOT/core/scripts/cli-hosted.yaml" \
  --output-root "$ROOT_PRECEDENCE_ROOT" >/dev/null
if grep -F -q 'HQ_ROOT="${HQ_ROOT:-${CLAUDE_PROJECT_DIR:-' \
  "$SCRIPTS/lib/forwarder.sh" && grep -F -q \
  'forwarder_exec "derive-trigger-facts.sh" "5.341.3" "live-project" "derive-trigger-facts" "true"' \
  "$ROOT_PRECEDENCE_ROOT/core/scripts/derive-trigger-facts.sh"; then
  pass 'live trigger-fact forwarder preserves CLAUDE_PROJECT_DIR root fallback'
else
  fail 'live trigger-fact forwarder preserves CLAUDE_PROJECT_DIR root fallback'
fi
mkdir -p "$ROOT_PRECEDENCE_ROOT/bin"
cat > "$ROOT_PRECEDENCE_ROOT/bin/hq" <<'HQ'
#!/usr/bin/env bash
printf '%s\n' "${HQ_NO_UPDATE_CHECK-}"
HQ
chmod +x "$ROOT_PRECEDENCE_ROOT/bin/hq"
NO_UPDATE_OUTPUT="$(PATH="$ROOT_PRECEDENCE_ROOT/bin:$PATH" \
  bash "$ROOT_PRECEDENCE_ROOT/core/scripts/derive-trigger-facts.sh" PreToolUse)"
if [ "$NO_UPDATE_OUTPUT" = "1" ]; then
  pass 'hook-time forwarder disables the CLI self-updater before exec'
else
  fail "hook-time forwarder disables the CLI self-updater before exec: got '$NO_UPDATE_OUTPUT'"
fi
mkdir -p "$INSTALL_ROOT/core/scripts/lib"
cp "$SCRIPTS/lib/cli-hosted-manifest.awk" "$INSTALL_ROOT/core/scripts/lib/cli-hosted-manifest.awk"
cat > "$INSTALL_ROOT/core/core.yaml" <<'YAML'
requiresHqCli: ">=5.269.0"
YAML
cat > "$INSTALL_ROOT/core/scripts/cli-hosted.yaml" <<'YAML'
entries:
  - path: core/scripts/fixture-live.sh
    command: fixture-live
    kind: generated
    root: live
    interpreter: bash
    min_cli: 5.112.0
    state: forwarded
    path_operands: none
    note: |
      synthetic row
  - path: core/scripts/fixture-newer.sh
    command: fixture-newer
    kind: generated
    root: cwd
    interpreter: bash
    min_cli: 5.270.0
    state: forwarded
    path_operands: none
    note: |
      synthetic row
YAML
MANIFEST_FILE="$INSTALL_ROOT/core/scripts/cli-hosted.yaml"
BASE_MANIFEST="$TMP/base-cli-hosted.yaml"
cp "$MANIFEST_FILE" "$BASE_MANIFEST"
CORE_YAML_FILE="$INSTALL_ROOT/core/core.yaml"
BASE_CORE_YAML="$TMP/base-core.yaml"
cp "$CORE_YAML_FILE" "$BASE_CORE_YAML"
RESOLVED_PIN="$(bash "$INSTALLER" --root "$INSTALL_ROOT" --resolve-only)"
EXPECTED_CI_PIN="$(sed -n 's/^HQ_CI_MIN_CLI="\([^"]*\)"$/\1/p' "$INSTALLER")"
if [ -n "$EXPECTED_CI_PIN" ] && [ "$RESOLVED_PIN" = "$EXPECTED_CI_PIN" ]; then
  pass 'resolve-only honors the CI-only minimum hq-cli pin'
else
  fail "resolve-only selects CI minimum from the installer: expected $EXPECTED_CI_PIN, got $RESOLVED_PIN"
fi
awk '{ gsub(/min_cli: 5\.270\.0/, "min_cli: 5.400.0"); print }' "$BASE_MANIFEST" > "$MANIFEST_FILE"
RESOLVED_FORWARDER_PIN="$(bash "$INSTALLER" --root "$INSTALL_ROOT" --resolve-only)"
if [ "$RESOLVED_FORWARDER_PIN" = "5.400.0" ]; then
  pass 'resolve-only preserves a higher forwarded min_cli over the CI minimum'
else
  fail "resolve-only selects higher forwarded min_cli 5.400.0: got $RESOLVED_FORWARDER_PIN"
fi
cp "$BASE_MANIFEST" "$MANIFEST_FILE"
printf 'requiresHqCli: ">=5.401.0"\n' > "$CORE_YAML_FILE"
RESOLVED_CORE_FLOOR="$(bash "$INSTALLER" --root "$INSTALL_ROOT" --resolve-only)"
if [ "$RESOLVED_CORE_FLOOR" = "5.401.0" ]; then
  pass 'resolve-only preserves a higher core.yaml floor over the CI minimum'
else
  fail "resolve-only selects higher core.yaml floor 5.401.0: got $RESOLVED_CORE_FLOOR"
fi
cp "$BASE_CORE_YAML" "$CORE_YAML_FILE"
REQUESTED_PIN="$(bash "$INSTALLER" --root "$INSTALL_ROOT" --resolve-only --version 5.299.0)"
if [ "$REQUESTED_PIN" = "5.299.0" ]; then
  pass 'resolve-only preserves an explicit requested version'
else
  fail "resolve-only preserves --version: got $REQUESTED_PIN"
fi
cat > "$MOCK_PREFIX/bin/hq" <<'HQ'
#!/usr/bin/env bash
if [ "${1-}" = "--version" ]; then printf '5.300.0\n'; exit 0; fi
# Like the real version gate when the server minimum is above the pin: without
# the opt-out, a command self-updates and exits without running.
if [ "${HQ_NO_UPDATE_CHECK-}" != "1" ]; then printf 'below the minimum required version\n' >&2; exit 75; fi
if [ "${1-}" = "core" ] && [ "${2-}" = "--help" ]; then exit 0; fi
exit 64
HQ
chmod +x "$MOCK_PREFIX/bin/hq"
GITHUB_PATH_FILE="$TMP/github-path"
GITHUB_ENV_FILE="$TMP/github-step-vars"
MOCK_NPM_LOG="$TMP/npm-installs"
: > "$MOCK_NPM_LOG"
CACHED_PREFIX="$TMP/cached-global"
CACHED_PATH_FILE="$TMP/cached-github-path"
mkdir -p "$CACHED_PREFIX/bin"
cat > "$CACHED_PREFIX/bin/hq" <<'HQ'
#!/usr/bin/env bash
if [ "${1-}" = "--version" ]; then printf '%s\n' "${HQ_MOCK_VERSION:?}"; exit 0; fi
if [ "${1-}" = "core" ] && [ "${2-}" = "--help" ]; then exit 0; fi
exit 64
HQ
chmod +x "$CACHED_PREFIX/bin/hq"
CACHED_OUTPUT="$(MOCK_NPM_PREFIX="$CACHED_PREFIX" MOCK_NPM_ROOT="$MOCK_NPM_ROOT" \
  MOCK_NPM_INSTALL_LOG="$MOCK_NPM_LOG" GITHUB_PATH="$CACHED_PATH_FILE" \
  HQ_MOCK_VERSION="$EXPECTED_CI_PIN" PATH="$MOCK_BIN:$PATH" \
  bash "$INSTALLER" --root "$INSTALL_ROOT" 2>&1)" || fail "cached pinned CLI is reused: $CACHED_OUTPUT"
if [ -s "$MOCK_NPM_LOG" ]; then
  fail 'already-installed selected hq version skips npm install'
else
  pass 'already-installed selected hq version skips npm install'
fi
if ! grep -F -q "$CACHED_PREFIX/bin" "$CACHED_PATH_FILE"; then
  fail 'cached CLI still exports the npm global bin directory through GITHUB_PATH'
else
  pass 'cached CLI still exports the npm global bin directory through GITHUB_PATH'
fi
if ! grep -F -q "hq --version: $EXPECTED_CI_PIN" <<<"$CACHED_OUTPUT"; then
  fail 'cached CLI still passes the final selected-version check'
else
  pass 'cached CLI still passes the final selected-version check'
fi
: > "$MOCK_NPM_LOG"
if [ ! -f "$INSTALLER" ]; then
  fail 'pinned CLI installer exists'
else
  install_output="$(MOCK_NPM_PREFIX="$MOCK_PREFIX" MOCK_NPM_ROOT="$MOCK_NPM_ROOT" \
    MOCK_NPM_INSTALL_LOG="$MOCK_NPM_LOG" GITHUB_PATH="$GITHUB_PATH_FILE" \
    GITHUB_ENV="$GITHUB_ENV_FILE" HQ_MOCK_VERSION="$EXPECTED_CI_PIN" PATH="$MOCK_BIN:$PATH" \
    bash "$INSTALLER" --root "$INSTALL_ROOT" 2>&1)" || {
      fail "pinned CLI installer succeeds: $install_output"
      install_output=""
    }
  if ! grep -qx 'HQ_NO_UPDATE_CHECK=1' "$GITHUB_ENV_FILE" 2>/dev/null; then
    fail 'installer turns the version gate off for later CI steps'
  else
    pass 'installer turns the version gate off for later CI steps'
  fi
  if ! grep -F -q "install -g @indigoai-us/hq-cli@$EXPECTED_CI_PIN --ignore-scripts" "$MOCK_NPM_LOG"; then
    fail 'installer selects the maximum manifest min_cli and suppresses package lifecycle scripts'
  else
    pass 'different installed version triggers npm install at the selected pin'
  fi
  if ! grep -F -q "$MOCK_PREFIX/bin" "$GITHUB_PATH_FILE"; then
    fail 'installer exports the npm global bin directory through GITHUB_PATH'
  else
    pass 'installer exports the npm global bin directory through GITHUB_PATH'
  fi
  if ! grep -F -q "hq --version: $EXPECTED_CI_PIN" <<<"$install_output"; then
    fail 'installer prints the installed hq version'
  else
    pass 'installer prints the installed hq version'
  fi
fi

WINDOWS_PREFIX="$TMP/windows-global"
WINDOWS_PATH_FILE="$TMP/windows-github-path"
mkdir -p "$WINDOWS_PREFIX"
cat > "$WINDOWS_PREFIX/hq" <<'HQ'
#!/usr/bin/env bash
if [ "${1-}" = "--version" ]; then printf '%s\n' "${HQ_MOCK_VERSION:?}"; exit 0; fi
if [ "${1-}" = "core" ] && [ "${2-}" = "--help" ]; then exit 0; fi
exit 64
HQ
chmod +x "$WINDOWS_PREFIX/hq"
if WINDOWS_INSTALL_OUTPUT="$(MOCK_NPM_PREFIX="$WINDOWS_PREFIX" MOCK_NPM_ROOT="$MOCK_NPM_ROOT" \
  MOCK_NPM_INSTALL_LOG="$MOCK_NPM_LOG" GITHUB_PATH="$WINDOWS_PATH_FILE" \
  HQ_MOCK_VERSION="$EXPECTED_CI_PIN" PATH="$MOCK_BIN:$PATH" \
  bash "$INSTALLER" --root "$INSTALL_ROOT" 2>&1)"; then
  if grep -F -q "$WINDOWS_PREFIX" "$WINDOWS_PATH_FILE" \
    && grep -F -q "hq --version: $EXPECTED_CI_PIN" <<<"$WINDOWS_INSTALL_OUTPUT"; then
    pass 'installer accepts an npm global bin placed directly in its prefix'
  else
    fail 'installer exports and validates a prefix-level Windows-style npm bin'
  fi
else
  fail "installer accepts a prefix-level Windows-style npm bin: $WINDOWS_INSTALL_OUTPUT"
fi

LATEST_PREFIX="$TMP/current-cli-prefix"
LATEST_PATH_FILE="$TMP/current-cli-github-path"
mkdir -p "$LATEST_PREFIX/bin"
cat > "$LATEST_PREFIX/bin/hq" <<'HQ'
#!/usr/bin/env bash
if [ "${1-}" = "--version" ]; then printf '%s\n' "${HQ_MOCK_VERSION:?}"; exit 0; fi
if [ "${1-}" = "core" ] && [ "${2-}" = "--help" ]; then exit 0; fi
exit 64
HQ
chmod +x "$LATEST_PREFIX/bin/hq"
LATEST_INSTALL_OUTPUT=""
if LATEST_INSTALL_OUTPUT="$(npm_config_prefix="$LATEST_PREFIX" MOCK_NPM_PREFIX="$MOCK_PREFIX" \
  MOCK_NPM_ROOT="$MOCK_NPM_ROOT" MOCK_NPM_INSTALL_LOG="$MOCK_NPM_LOG" \
  GITHUB_PATH="$LATEST_PATH_FILE" HQ_MOCK_VERSION=5.277.0 PATH="$MOCK_BIN:$PATH" \
  bash "$INSTALLER" --root "$INSTALL_ROOT" --version latest 2>&1)"; then
  if grep -F -q 'install -g @indigoai-us/hq-cli@latest --ignore-scripts' "$MOCK_NPM_LOG" \
    && grep -F -q "$LATEST_PREFIX/bin" "$LATEST_PATH_FILE" \
    && grep -F -q 'hq --version: 5.277.0' <<<"$LATEST_INSTALL_OUTPUT"; then
    pass 'installer can install latest into a separate npm prefix and reports the resolved version'
  else
    fail 'latest installer selects the separate prefix and reports the resolved hq version'
  fi
else
  fail "installer accepts --version latest: $LATEST_INSTALL_OUTPUT"
fi

make_guard_root() {
  local tree="$1" call="${2:-archive-old-threads}" root_mode="${3:-live}"
  mkdir -p "$tree/core/scripts/ci"
  cat > "$tree/core/scripts/cli-hosted.yaml" <<YAML
entries:
  - path: core/scripts/fixture-live.sh
    command: fixture-live
    kind: generated
    root: $root_mode
    interpreter: bash
    min_cli: 5.269.0
    state: forwarded
    path_operands: none
    note: |
      synthetic parity row
YAML
  cp "$GUARD" "$tree/core/scripts/check-cli-hosted.sh"
  cp "$GENERATOR" "$tree/core/scripts/generate-forwarders.sh"
  cat > "$tree/core/scripts/ci/install-pinned-hq-cli.sh" <<SH
#!/usr/bin/env bash
if hq core $call --session-files-file "\$FILES_TOUCHED_FILE"; then :; fi
SH
  chmod +x "$tree/core/scripts/ci/install-pinned-hq-cli.sh"
  bash "$GENERATOR" --manifest "$tree/core/scripts/cli-hosted.yaml" --output-root "$tree" >/dev/null
  git -C "$tree" init -q
  git -C "$tree" add -A
}

write_catalog() {
  local file="$1" fixture_root="${2:-live}" archive_name="${3:-archive-old-threads}"
  cat > "$file" <<JSON
[
  {"name":"fixture-live","execution":"native","root":"$fixture_root"},
  {"name":"$archive_name","execution":"native","root":"live"},
  {"name":"commands","execution":"native","root":"cwd"}
]
JSON
}

write_release_changelog() {
  local version="$1" supports="$2"
  mkdir -p "$MOCK_NPM_ROOT/@indigoai-us/hq-cli"
  if [ "$supports" = yes ]; then
    printf '# Changelog\n\n## [%s]\n\n- Add `hq core commands --json`.\n' "$version" \
      > "$MOCK_NPM_ROOT/@indigoai-us/hq-cli/CHANGELOG.md"
  else
    printf '# Changelog\n\n## [%s]\n\n- Existing CLI release.\n' "$version" \
      > "$MOCK_NPM_ROOT/@indigoai-us/hq-cli/CHANGELOG.md"
  fi
}

run_guard() {
  local tree="$1" version="$2" catalog="$3" catalog_fails="$4" required_ci="${5:-0}" out="$TMP/guard.out" err="$TMP/guard.err"
  local status=0
  if MOCK_NPM_PREFIX="$MOCK_PREFIX" MOCK_NPM_ROOT="$MOCK_NPM_ROOT" \
    HQ_MOCK_VERSION="$version" HQ_MOCK_CATALOG_FILE="$catalog" \
    HQ_MOCK_CATALOG_FAIL="$catalog_fails" HQ_CLI_REQUIRED_IN_CI="$required_ci" PATH="$MOCK_BIN:$PATH" \
    bash "$GUARD" --root "$tree" --manifest "$tree/core/scripts/cli-hosted.yaml" >"$out" 2>"$err"; then
    status=0
  else
    status=$?
  fi
  printf '%s\n' "$status"
}

expect_guard_failure() {
  local tree="$1" version="$2" catalog="$3" fail_catalog="$4" needle="$5" label="$6" required_ci="${7:-0}" status
  status="$(run_guard "$tree" "$version" "$catalog" "$fail_catalog" "$required_ci")"
  if [ "$status" -eq 0 ]; then
    fail "$label: guard accepted an invalid catalog or call site"
  elif ! grep -F -q -- "$needle" "$TMP/guard.err"; then
    cat "$TMP/guard.err" >&2
    fail "$label: guard output did not include [$needle]"
  else
    pass "$label"
  fi
}

CATALOG="$TMP/catalog.json"
write_catalog "$CATALOG"
write_release_changelog 5.276.0 no
TREE="$TMP/guard-clean"
make_guard_root "$TREE"
status="$(run_guard "$TREE" 5.276.0 "$CATALOG" 0)"
if [ "$status" -ne 0 ]; then
  fail 'supported CLI catalog passes when every row and allow-listed call site is registered'
elif ! grep -F -q 'cli-hosted manifest and backmerge checks passed' "$TMP/guard.out"; then
  fail 'clean catalog guard emits its success line'
else
  pass 'supported CLI catalog passes when every row and allow-listed call site is registered'
fi

TREE="$TMP/guard-live-project-root"
make_guard_root "$TREE" archive-old-threads live-project
write_catalog "$CATALOG"
status="$(run_guard "$TREE" 5.276.0 "$CATALOG" 0)"
if [ "$status" -ne 0 ]; then
  fail 'live-project wrapper root maps to the native live catalog capability'
else
  pass 'live-project wrapper root maps to the native live catalog capability'
fi

TREE="$TMP/guard-missing-command"
make_guard_root "$TREE"
write_catalog "$CATALOG" live archive-old-threads
cat > "$CATALOG" <<'JSON'
[
  {"name":"archive-old-threads","execution":"native","root":"live"},
  {"name":"commands","execution":"native","root":"cwd"}
]
JSON
expect_guard_failure "$TREE" 5.276.0 "$CATALOG" 0 \
  'core/scripts/fixture-live.sh: hq core fixture-live is missing from hq core commands' \
  'negative control: a manifest command missing from the CLI catalog fails'

TREE="$TMP/guard-root-mismatch"
make_guard_root "$TREE"
write_catalog "$CATALOG" cwd
expect_guard_failure "$TREE" 5.276.0 "$CATALOG" 0 \
  'core/scripts/fixture-live.sh: hq core fixture-live root is cwd, expected live' \
  'negative control: a manifest root-mode mismatch fails'

TREE="$TMP/guard-allowlisted-call"
make_guard_root "$TREE" unsupported-command
write_catalog "$CATALOG"
expect_guard_failure "$TREE" 5.276.0 "$CATALOG" 0 \
  'core/scripts/ci/install-pinned-hq-cli.sh: hq core unsupported-command is missing from hq core commands' \
  'negative control: an allow-listed source calling an unlisted CLI command fails'

TREE="$TMP/guard-old-cli"
make_guard_root "$TREE"
write_release_changelog 5.276.0 no
status="$(run_guard "$TREE" 5.276.0 "$CATALOG" 1)"
if [ "$status" -ne 0 ]; then
  fail 'pre-catalog published CLI defers catalog parity'
elif ! grep -F -q 'catalog parity deferred' "$TMP/guard.out"; then
  fail 'pre-catalog published CLI reports why catalog parity is deferred'
else
  pass 'pre-catalog published CLI defers parity with a clear explanation'
fi

TREE="$TMP/guard-old-cli-required"
make_guard_root "$TREE"
write_release_changelog 5.276.0 no
expect_guard_failure "$TREE" 5.276.0 "$CATALOG" 1 \
  'hq-cli 5.276.0: hq core commands --json is unavailable; catalog parity is required in CI' \
  'negative control: CI mode fails closed when the installed CLI has no catalog' 1

TREE="$TMP/guard-released-cli-missing-command"
make_guard_root "$TREE"
write_release_changelog 5.277.0 yes
expect_guard_failure "$TREE" 5.277.0 "$CATALOG" 1 \
  'hq-cli 5.277.0: published CHANGELOG.md contains hq core commands --json but the command is unavailable' \
  'negative control: missing catalog command fails once the installed release changelog advertises it'

# Regression: 2026-12-04 hq-pro raised its minimum CLI above the CI pin. The
# guard ran in the installer's workflow step without HQ_NO_UPDATE_CHECK, so hq
# self-updated, printed nothing on stdout and exited 0, and the catalog parser
# crashed on empty JSON. The guard must turn the gate off itself.
TREE="$TMP/guard-version-gate"
make_guard_root "$TREE"
write_catalog "$CATALOG"
write_release_changelog 5.277.0 yes
if env -u HQ_NO_UPDATE_CHECK MOCK_NPM_PREFIX="$MOCK_PREFIX" MOCK_NPM_ROOT="$MOCK_NPM_ROOT" \
  HQ_MOCK_VERSION=5.277.0 HQ_MOCK_CATALOG_FILE="$CATALOG" HQ_MOCK_CATALOG_FAIL=0 \
  HQ_MOCK_VERSION_GATE=1 HQ_CLI_REQUIRED_IN_CI=1 PATH="$MOCK_BIN:$PATH" \
  bash "$GUARD" --root "$TREE" --manifest "$TREE/core/scripts/cli-hosted.yaml" \
  >"$TMP/guard.out" 2>"$TMP/guard.err"; then
  pass 'guard disables the hq-pro version gate so a raised server minimum cannot blank the catalog'
else
  cat "$TMP/guard.err" >&2
  fail 'guard must set HQ_NO_UPDATE_CHECK=1 so the version gate cannot replace the catalog with a self-update'
fi

EMPTY_CATALOG="$TMP/empty-catalog.json"
: > "$EMPTY_CATALOG"
TREE="$TMP/guard-empty-catalog"
make_guard_root "$TREE"
expect_guard_failure "$TREE" 5.277.0 "$EMPTY_CATALOG" 0 \
  'hq-cli 5.277.0: hq core commands --json exited 0 but printed no catalog' \
  'negative control: an empty catalog fails closed with a clear message' 1

INVALID_CATALOG="$TMP/invalid-catalog.json"
printf 'not json\n' > "$INVALID_CATALOG"
TREE="$TMP/guard-invalid-catalog"
make_guard_root "$TREE"
expect_guard_failure "$TREE" 5.277.0 "$INVALID_CATALOG" 0 \
  'hq core commands --json printed invalid JSON' \
  'negative control: an invalid catalog fails closed with a clear message' 1
if grep -F -q 'SyntaxError' "$TMP/guard.err" && grep -F -q 'at JSON.parse' "$TMP/guard.err"; then
  fail 'invalid catalog reports a clear message instead of a JSON.parse stack trace'
else
  pass 'invalid catalog reports a clear message instead of a JSON.parse stack trace'
fi

WINDOWS_JOB="$(sed -n '/^  shell-smoke-windows:$/,/^  shell-smoke-macos:$/p' "$ROOT/.github/workflows/pr-checks.yml" | sed '$d')"
RESOLVE_STEP_LINE="$(grep -n 'name: Resolve Windows hq CLI cache inputs' <<<"$WINDOWS_JOB" | cut -d: -f1 || true)"
CACHE_STEP_LINE="$(grep -n 'uses: actions/cache@0057852bfaa89a56745cba8c7296529d2fc39830' <<<"$WINDOWS_JOB" | cut -d: -f1 || true)"
INSTALL_STEP_LINE="$(grep -n 'name: Install pinned hq CLI for forwarded scaffold scripts' <<<"$WINDOWS_JOB" | cut -d: -f1 || true)"
if [ -n "$RESOLVE_STEP_LINE" ] && [ -n "$CACHE_STEP_LINE" ] && [ -n "$INSTALL_STEP_LINE" ] \
  && [ "$RESOLVE_STEP_LINE" -lt "$CACHE_STEP_LINE" ] && [ "$CACHE_STEP_LINE" -lt "$INSTALL_STEP_LINE" ] \
  && grep -Fq 'bash core/scripts/ci/install-pinned-hq-cli.sh --resolve-only' <<<"$WINDOWS_JOB" \
  && grep -Fq 'npm prefix -g' <<<"$WINDOWS_JOB" && grep -Fq 'npm root -g' <<<"$WINDOWS_JOB" \
  && grep -Fq 'runner.os' <<<"$WINDOWS_JOB" && grep -Fq 'runner.arch' <<<"$WINDOWS_JOB" \
  && grep -Fq 'steps.hq_cli_cache.outputs.version' <<<"$WINDOWS_JOB" \
  && grep -Fq "hashFiles('core/scripts/ci/install-pinned-hq-cli.sh')" <<<"$WINDOWS_JOB" \
  && grep -Fq 'outputs.npm_root' <<<"$WINDOWS_JOB" \
  && grep -Fq 'outputs.npm_prefix' <<<"$WINDOWS_JOB" \
  && grep -Fq '\@indigoai-us\hq-cli' <<<"$WINDOWS_JOB" \
  && grep -Fq '\hq.cmd' <<<"$WINDOWS_JOB" \
  && grep -Fq '\hq.ps1' <<<"$WINDOWS_JOB"; then
  pass 'Windows job resolves the pinned version and restores the versioned npm global CLI cache before install'
else
  fail 'Windows job caches the pinned npm global CLI package and shims by runner, version, and installer hash'
fi

if [ "$failures" -gt 0 ]; then exit 1; fi
printf 'cli-hosted pinned CLI and catalog tests passed\n'
