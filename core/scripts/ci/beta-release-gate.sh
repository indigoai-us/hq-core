#!/usr/bin/env bash
# beta-release-gate.sh: decide whether staging main may be tagged as a beta.
#
# A beta reaches beta-channel machines within minutes, and those machines run
# the published hq-cli. A beta is allowed only when the published hq-cli can
# run it:
#
#   1. core/core.yaml requiresHqCli (">=X.Y.Z") is at or below the published
#      hq-cli version, so the beta does not demand a CLI nobody can install.
#   2. Compared with the last stable hq-core release, no file the published
#      hq-cli pins by SHA-256 changes to bytes it does not know, and no file it
#      still names is deleted. This is released-hash-guard.sh with the stable
#      release as the base and the beta commit as the head.
#
# Input: --released, a directory written by fetch-released-hq-cli-pins.sh.
#
# Usage:
#   beta-release-gate.sh --repo DIR --stable COMMIT --head COMMIT --released DIR
#
# Exit 0: the beta may be tagged.
# Exit 1: it may not; the reasons are printed.
# Exit 2: usage or input error (the caller treats this as "may not").
set -euo pipefail

REPO=""
STABLE=""
HEAD=""
RELEASED=""

usage() {
  printf 'usage: %s --repo DIR --stable COMMIT --head COMMIT --released DIR\n' "${0##*/}" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || usage; REPO="$2"; shift 2 ;;
    --stable) [ "$#" -ge 2 ] || usage; STABLE="$2"; shift 2 ;;
    --head) [ "$#" -ge 2 ] || usage; HEAD="$2"; shift 2 ;;
    --released) [ "$#" -ge 2 ] || usage; RELEASED="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$REPO" ] && [ -n "$STABLE" ] && [ -n "$HEAD" ] && [ -n "$RELEASED" ] || usage

say() { printf 'beta-release-gate: %s\n' "$*"; }
err() { printf 'beta-release-gate: error: %s\n' "$*" >&2; }

[ -d "$REPO/.git" ] || [ -f "$REPO/.git" ] || { err "$REPO is not a git checkout"; exit 2; }
[ -s "$RELEASED/version" ] || { err "$RELEASED/version is missing or empty"; exit 2; }
released_version="$(tr -d '[:space:]' < "$RELEASED/version")"
[[ "$released_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || { err "released hq-cli version '$released_version' is not a stable X.Y.Z"; exit 2; }
git -C "$REPO" rev-parse --verify --quiet "$STABLE^{commit}" >/dev/null \
  || { err "stable release commit $STABLE is not in $REPO"; exit 2; }
git -C "$REPO" rev-parse --verify --quiet "$HEAD^{commit}" >/dev/null \
  || { err "head commit $HEAD is not in $REPO"; exit 2; }

blocked=0

# 1. The CLI floor the beta declares.
core_yaml="$(git -C "$REPO" show "$HEAD:core/core.yaml" 2>/dev/null)" \
  || { err "core/core.yaml is missing at $HEAD"; exit 2; }
floor="$(printf '%s\n' "$core_yaml" | awk '/^requiresHqCli[[:space:]]*:/ { sub(/^requiresHqCli[[:space:]]*:[[:space:]]*/, ""); gsub(/["'"'"'[:space:]]/, ""); print; exit }')"
case "$floor" in
  ">="*) floor="${floor#>=}" ;;
  *) err "requiresHqCli '$floor' at $HEAD is not of the form >=X.Y.Z"; exit 2 ;;
esac
[[ "$floor" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  || { err "requiresHqCli floor '$floor' at $HEAD is not X.Y.Z"; exit 2; }
highest="$(printf '%s\n%s\n' "$floor" "$released_version" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)"
if [ "$highest" != "$released_version" ]; then
  err "requiresHqCli >=$floor is above the published hq-cli $released_version. Publish hq-cli $floor first."
  blocked=1
else
  say "requiresHqCli >=$floor is met by the published hq-cli $released_version"
fi

# 2. Pinned files, compared with the last stable release.
guard="$(dirname "${BASH_SOURCE[0]}")/released-hash-guard.sh"
[ -f "$guard" ] || { err "missing $guard"; exit 2; }
set +e
bash "$guard" --repo "$REPO" --base "$STABLE" --head "$HEAD" --released "$RELEASED"
rc=$?
set -e
case "$rc" in
  0) ;;
  1) blocked=1 ;;
  *) err "released-hash-guard.sh exited $rc"; exit 2 ;;
esac

if [ "$blocked" -ne 0 ]; then
  err "do not tag a beta from $HEAD until the published hq-cli accepts it"
  exit 1
fi
say "the published hq-cli $released_version can run $HEAD; the beta may be tagged"
