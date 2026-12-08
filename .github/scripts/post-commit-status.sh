#!/usr/bin/env bash
#
# post-commit-status.sh STATE DESCRIPTION
#
# Posts the hq/deliverable commit status on GITHUB_SHA in GITHUB_REPOSITORY,
# linking the current run. STATE is pending, success or failure. Needs
# GITHUB_TOKEN with statuses: write. The token goes in a header read from
# stdin, never on the command line.
set -euo pipefail

state="${1:?state required: pending|success|failure}"
description="${2:-}"
case "$state" in
  pending|success|failure|error) ;;
  *) echo "unknown state: $state" >&2; exit 2 ;;
esac
: "${GITHUB_TOKEN:?GITHUB_TOKEN is required}"
: "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"
: "${GITHUB_SHA:?GITHUB_SHA is required}"
api="${GITHUB_API_URL:-https://api.github.com}"
target=""
if [ -n "${GITHUB_RUN_ID:-}" ]; then
  target="${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"
fi

body="$(jq -cn --arg s "$state" --arg d "${description:0:140}" --arg t "$target" \
  '{state: $s, context: "hq/deliverable", description: $d} + (if $t == "" then {} else {target_url: $t} end)')"

printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN" |
  curl --silent --show-error --fail --max-time 30 \
    --config - \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    -X POST "$api/repos/$GITHUB_REPOSITORY/statuses/$GITHUB_SHA" \
    --data "$body" > /dev/null

echo "hq/deliverable: $state on $GITHUB_SHA"
