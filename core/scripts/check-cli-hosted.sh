#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ROOT="$DEFAULT_ROOT"
MANIFEST=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --root)
      [ "$#" -ge 2 ] || { echo "--root requires a path" >&2; exit 64; }
      ROOT="$2"
      shift 2
      ;;
    --manifest)
      [ "$#" -ge 2 ] || { echo "--manifest requires a path" >&2; exit 64; }
      MANIFEST="$2"
      shift 2
      ;;
    *)
      printf 'unknown argument: %s\n' "$1" >&2
      exit 64
      ;;
  esac
done

case "$ROOT" in
  /*) ;;
  *) ROOT="$PWD/$ROOT" ;;
esac
if [ -z "$MANIFEST" ]; then
  MANIFEST="$ROOT/core/scripts/cli-hosted.yaml"
else
  case "$MANIFEST" in
    /*) ;;
    *) MANIFEST="$PWD/$MANIFEST" ;;
  esac
fi

if ! git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  printf '%s: root is not a git worktree\n' "$ROOT" >&2
  exit 1
fi
if [ ! -r "$MANIFEST" ]; then
  printf '%s: manifest is missing or unreadable\n' "$MANIFEST" >&2
  exit 1
fi

TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/hq-cli-hosted-guard.XXXXXX")"
trap 'rm -rf "$TEMP_DIR"' EXIT
ROWS="$TEMP_DIR/rows.tsv"
if ! awk -f "$SCRIPT_DIR/lib/cli-hosted-manifest.awk" "$MANIFEST" > "$ROWS"; then
  exit 1
fi

# The catalog check runs against the pinned CLI. With the update check on, an
# hq-pro minimum above that pin makes hq install the latest CLI, print
# "Rerun your command" to stderr and exit 0 with nothing on stdout. The
# installer's export does not reach the shell that runs this script when both
# run in one workflow step, so set it here for every hq call below.
export HQ_NO_UPDATE_CHECK=1

failures=0
fail() {
  printf '%s: %s\n' "$1" "$2" >&2
  failures=$((failures + 1))
}

source_lines() {
  local path="$1" language=shell
  case "$path" in
    *.js|*.mjs) language=javascript ;;
  esac
  awk -v language="$language" -f "$SCRIPT_DIR/lib/cli-hosted-executable-lines.awk" "$ROOT/$path"
}

hybrid_has_command() {
  local path="$1" command="$2"
  source_lines "$path" | awk -v expected="$command" '
    function has_expected(line, rest, after_core, prefix, length_expected, following) {
      rest = line
      while (match(rest, /hq[[:space:]]+core/)) {
        prefix = substr(rest, 1, RSTART - 1)
        if (prefix == "" || substr(prefix, length(prefix), 1) !~ /[[:alnum:]_-]/) {
          after_core = substr(rest, RSTART + RLENGTH)
          sub(/^[[:space:]]+/, "", after_core)
          if (after_core ~ /^--hq-root=/) {
            sub(/^--hq-root=[^[:space:];|&]+[[:space:]]*/, "", after_core)
          } else if (after_core ~ /^--hq-root[[:space:]]+/) {
            sub(/^--hq-root[[:space:]]+/, "", after_core)
            if (after_core ~ /^"[^"]*"/) sub(/^"[^"]*"[[:space:]]*/, "", after_core)
            else if (after_core ~ /^\047[^\047]*\047/) sub(/^\047[^\047]*\047[[:space:]]*/, "", after_core)
            else sub(/^[^[:space:];|&]+[[:space:]]*/, "", after_core)
          }
          length_expected = length(expected)
          following = substr(after_core, length_expected + 1, 1)
          if (substr(after_core, 1, length_expected) == expected &&
              (following == "" || following ~ /[[:space:];|&)]/)) return 1
        }
        rest = substr(rest, RSTART + 1)
      }
      return 0
    }
    has_expected($0) { found = 1 }
    END { exit !found }
  '
}

is_explicitly_allowed_cli_source() {
  case "$1" in
    # The generator embeds hq core in printf templates for generated forwarders.
    core/scripts/generate-forwarders.sh) return 0 ;;
    # The shared runtime executes the manifest-selected command for forwarders.
    core/scripts/lib/forwarder.sh) return 0 ;;
    # The checker has hq core in diagnostics and documents future catalog checks.
    core/scripts/check-cli-hosted.sh) return 0 ;;
    # The CI installer probes for the hidden core group before running tests.
    core/scripts/ci/install-pinned-hq-cli.sh) return 0 ;;
    # setup.sh calls hq core restore-hook-settings directly when hq is on PATH.
    core/scripts/setup.sh) return 0 ;;
    # Thin compat forwarders for /run-project and /super-conductor -> native hq core.
    .claude/scripts/run-project.sh) return 0 ;;
    core/scripts/run-project-state.sh) return 0 ;;
    .claude/scripts/monitor-project.sh) return 0 ;;
    core/scripts/super-conductor-heartbeat.sh) return 0 ;;
    # Thin compat forwarder for company-jobs / systemd callers -> hq core agent-session.
    core/scripts/hq-agent-session.sh) return 0 ;;
    # check-skill-edit.sh verifies intent-index freshness via hq core build-intent-index.
    core/scripts/check-skill-edit.sh) return 0 ;;
    # Thin compat forwarders for global ~/.hq/git-hooks/* stubs and hq-cli 5.345.338 callers (DEV-9960).
    core/scripts/lib/git-hooks-dispatcher.sh|core/scripts/commit-secret-scan.sh|core/scripts/push-guard.sh|core/scripts/hq-fingerprint-hooks.sh) return 0 ;;
    # Thin compat forwarder kept while pinned check-hq-hooks.sh checks for it (DEV-9961).
    core/scripts/detect-stale-review-base.sh) return 0 ;;
    # Upgrade migrator rewrites retired script paths in personal/ and companies/*/ to `hq core` text.
    core/scripts/migrate-retired-core-callers.mjs) return 0 ;;
    # These look up the conduct runner with hq core conduct-runner-resolve;
    # the rest of each script stays bash.
    core/scripts/lanes-workers.sh) return 0 ;;
    # Checks repo-run-registry status via hq core repo-run-registry; the rest stays bash.
    core/scripts/codex-preflight.sh) return 0 ;;
    *) return 1 ;;
  esac
}

check_cli_command_catalog_parity() {
  local version catalog_file catalog_error npm_root changelog
  if ! command -v hq >/dev/null 2>&1; then
    fail "core/scripts/cli-hosted.yaml" "pinned hq-cli is not on PATH"
    return
  fi
  if ! version="$(hq --version 2>/dev/null)" || [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][A-Za-z0-9.-]+)?$ ]]; then
    fail "core/scripts/cli-hosted.yaml" "could not read a valid hq-cli version"
    return
  fi

  catalog_file="$TEMP_DIR/commands.json"
  catalog_error="$TEMP_DIR/commands.err"
  if hq core commands --json > "$catalog_file" 2> "$catalog_error"; then
    if [ ! -s "$catalog_file" ]; then
      fail "core/scripts/cli-hosted.yaml" "hq-cli $version: hq core commands --json exited 0 but printed no catalog; stderr: $(head -c 400 "$catalog_error" | tr '\n' ' ')"
      return
    fi
    if ! node "$SCRIPT_DIR/ci/check-cli-hosted-catalog.mjs" \
      --root "$ROOT" --rows "$ROWS" --scanner "$SCRIPT_DIR/lib/cli-hosted-executable-lines.awk" \
      --catalog "$catalog_file"; then
      failures=$((failures + 1))
    fi
    return
  fi

  if [ "${HQ_CLI_REQUIRED_IN_CI:-0}" = "1" ]; then
    fail "core/scripts/cli-hosted.yaml" "hq-cli $version: hq core commands --json is unavailable; catalog parity is required in CI"
    return
  fi
  if ! command -v npm >/dev/null 2>&1 || ! npm_root="$(npm root -g 2>/dev/null)"; then
    fail "core/scripts/cli-hosted.yaml" "hq core commands --json failed and the installed CLI changelog could not be located"
    return
  fi
  changelog="$npm_root/@indigoai-us/hq-cli/CHANGELOG.md"
  if [ ! -r "$changelog" ]; then
    fail "core/scripts/cli-hosted.yaml" "hq core commands --json failed and the installed CLI CHANGELOG.md is unreadable"
    return
  fi
  if grep -F -q 'hq core commands --json' "$changelog"; then
    fail "core/scripts/cli-hosted.yaml" "hq-cli $version: published CHANGELOG.md contains hq core commands --json but the command is unavailable"
    return
  fi
  printf 'catalog parity deferred: published hq-cli %s predates hq core commands --json\n' "$version"
}

GENERATED_ROOT="$TEMP_DIR/generated"
if ! bash "$SCRIPT_DIR/generate-forwarders.sh" --manifest "$MANIFEST" --output-root "$GENERATED_ROOT"; then
  fail "core/scripts/cli-hosted.yaml" "forwarder generation failed"
else
  while IFS="$(printf '\t')" read -r path command kind _root _interpreter _min_cli state _path_operands _no_update_check _stdin_closed; do
    if [ "$kind" = "generated" ] && [ "$state" = "forwarded" ]; then
      if [ ! -f "$ROOT/$path" ] || ! cmp -s "$GENERATED_ROOT/$path" "$ROOT/$path"; then
        fail "$path" "generated forwarder differs from manifest"
      fi
      index_mode="$(git -C "$ROOT" ls-files -s -- "$path" | awk 'NR == 1 { print $1 }')"
      if [ "$index_mode" != "100755" ]; then
        fail "$path" "generated forwarder index mode is ${index_mode:-missing}, expected 100755"
      fi
    fi

    # A retired or deleted script is not a row here. It is an entry with state
    # removed in core/functions.yaml; the function manifest check fails when
    # the file is back on disk or something still names it.

    if [ "$kind" = "hybrid" ] && [ "$state" = "forwarded" ]; then
      if [ ! -f "$ROOT/$path" ] || ! hybrid_has_command "$path" "$command"; then
        fail "$path" "hybrid row has no executable hq core $command invocation"
      fi
    fi
  done < "$ROWS"
fi

tracked_scripts="$(git -C "$ROOT" ls-files -- core/scripts .claude/hooks)"
SOURCE_LINES="$TEMP_DIR/source-lines.txt"
while IFS= read -r file; do
  [ -n "$file" ] || continue
  case "$file" in
    core/scripts/tests/*|.claude/hooks/tests/*) continue ;;
    *.sh|*.mjs|*.js) ;;
    *) continue ;;
  esac
  [ -f "$ROOT/$file" ] || continue
  if ! source_lines "$file" > "$SOURCE_LINES"; then
    fail "$file" "executable-line scan failed"
    continue
  fi
  if grep -E -q '(^|[^[:alnum:]_-])hq[[:space:]]+core([^[:alnum:]_-]|$)' "$SOURCE_LINES"; then
    registered="$(awk -F '\t' -v wanted="$file" '$1 == wanted { found = 1 } END { exit !found }' "$ROWS" && echo yes || true)"
    if [ "$registered" != "yes" ] && ! is_explicitly_allowed_cli_source "$file"; then
      fail "$file" "unmanifested executable hq core call lacks a manifest row or explicit allow-list entry"
    fi
  fi
done <<EOF
$tracked_scripts
EOF

check_cli_command_catalog_parity

if [ "$failures" -gt 0 ]; then
  exit 1
fi
printf 'cli-hosted manifest and backmerge checks passed\n'
