#!/usr/bin/env bash
#
# start-check-team-version.sh — which hq CLI team build should the start check use?
#
# channels/team.json needs a staff sign-in that CI does not have. Instead the
# hq-cli team-channel run sends each published team version here as a
# repository_dispatch (event hq-cli-team-published), and that run keeps it as
# the artifact hq-cli-team-version. A push to main reads the newest one.
#
# Writes OUT_FILE as JSON {version, git_sha, manifest_sha256} when a team
# version is known, else writes the reason to OUT_FILE.reason. Never fails the
# job: an unknown version means the check runs on the stable CLI and says so.
# The build itself is verified later against its signed release manifest.
#
# Env: OUT_FILE (required), EVENT_NAME, PAYLOAD_VERSION, PAYLOAD_GIT_SHA,
# PAYLOAD_MANIFEST_SHA256 (repository_dispatch), GITHUB_TOKEN (actions: read),
# GITHUB_REPOSITORY.
set -uo pipefail

: "${OUT_FILE:?OUT_FILE is required}"
rm -f "$OUT_FILE" "$OUT_FILE.reason"

unknown() {
  printf '%s' "$1" > "$OUT_FILE.reason"
  echo "team version unknown: $1"
  exit 0
}

# write_if_valid VERSION GIT_SHA MANIFEST_SHA256
write_if_valid() {
  local v="$1" s="$2" m="$3"
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+-team\.[0-9]+\.g[0-9a-f]{7,40}$ ]] || unknown "not a team version: ${v:0:60}"
  [[ "$s" =~ ^[0-9a-f]{40}$ ]] || unknown "the commit is not a full sha"
  [[ "$m" =~ ^[0-9a-f]{64}$ ]] || unknown "the manifest sha256 is not 64 hex characters"
  [[ "$s" == "${v##*.g}"* ]] || unknown "version $v does not name commit $s"
  jq -cn --arg v "$v" --arg s "$s" --arg m "$m" '{version: $v, git_sha: $s, manifest_sha256: $m}' > "$OUT_FILE"
  echo "team version: $v"
}

if [ "${EVENT_NAME:-}" = "repository_dispatch" ]; then
  write_if_valid "${PAYLOAD_VERSION:-}" "${PAYLOAD_GIT_SHA:-}" "${PAYLOAD_MANIFEST_SHA256:-}"
  exit 0
fi

[ -n "${GITHUB_TOKEN:-}" ] || unknown "no token to read the last published team version"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
api="${GITHUB_API_URL:-https://api.github.com}"
work="$(mktemp -d "${TMPDIR:-/tmp}/hq-team-version.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# gh_get URL OUT — GET with the token in a header read from stdin, never argv.
gh_get() {
  printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN" |
    curl --silent --show-error --fail --location --max-time 30 --config - \
      -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" \
      -o "$2" "$1"
}

gh_get "$api/repos/$GITHUB_REPOSITORY/actions/artifacts?name=hq-cli-team-version&per_page=20" "$work/list.json" ||
  unknown "could not list the hq-cli-team-version artifacts"
url="$(jq -r '[.artifacts[] | select(.expired == false)] | sort_by(.created_at) | last | .archive_download_url // empty' "$work/list.json")"
[ -n "$url" ] || unknown "no hq-cli-team-version artifact yet (no team publish has reached this repo)"
gh_get "$url" "$work/artifact.zip" || unknown "could not download the hq-cli-team-version artifact"
unzip -p "$work/artifact.zip" team-version.json > "$work/team-version.json" 2>/dev/null ||
  unknown "the hq-cli-team-version artifact has no team-version.json"
write_if_valid \
  "$(jq -r '.version // empty' "$work/team-version.json")" \
  "$(jq -r '.git_sha // empty' "$work/team-version.json")" \
  "$(jq -r '.manifest_sha256 // empty' "$work/team-version.json")"
