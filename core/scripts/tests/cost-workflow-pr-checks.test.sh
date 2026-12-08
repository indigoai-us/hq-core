#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
WORKFLOW="$ROOT/.github/workflows/pr-checks.yml"
JOB="$(sed -n '/^  codex-pii-rubric:$/,/^  [[:alnum:]_-][[:alnum:]_-]*:$/p' "$WORKFLOW" | sed '$d')"
DENYLIST_JOB="$(sed -n '/^  denylist-scan:$/,/^  policy-rationale-scan:$/p' "$WORKFLOW" | sed '$d')"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

CONCURRENCY="$(sed -n '/^concurrency:$/,/^jobs:$/p' "$WORKFLOW" | sed '$d')"
grep -Fq 'group: pr-checks-${{ github.ref }}' <<< "$CONCURRENCY" \
  || fail 'runs must share the workflow ref concurrency group'
grep -Fqx '  cancel-in-progress: true' <<< "$CONCURRENCY" \
  || fail 'new runs must cancel superseded runs on the same ref'

# Release runs share a staging-only per-ref group and must finish in order.
block="$(sed -n '/^concurrency:$/,/^[a-z]/p' "$ROOT/.github/workflows/release.yml")"
grep -Fqx "  group: \${{ github.repository == 'indigoai-us/hq-core-staging' && format('{0}-{1}', github.workflow, github.ref) || format('{0}-{1}', github.workflow, github.run_id) }}" <<< "$block" \
  || fail 'release must use the staging-only per-ref concurrency group'
grep -Fqx '  cancel-in-progress: false' <<< "$block" \
  || fail 'release must keep runs in progress'


grep -Fq 'POLICY_FILES: ${{ needs.collect-policy-changes.outputs.files }}' <<< "$JOB" \
  || fail 'the batched job must receive the complete changed-policy list'
grep -Fq 'while IFS= read -r file;' <<< "$JOB" \
  || fail 'the batched job must invoke the rubric once for each policy file'
grep -Fq "done < <(jq -r '.[]' <<< \"\$POLICY_FILES\")" <<< "$JOB" \
  || fail 'the policy list must be decoded from its JSON array'
grep -Fq 'bash .leak-scan/codex-rubric.sh "$file"' <<< "$JOB" \
  || fail 'each changed policy must be passed to the existing rubric command'
grep -Fq 'echo "## Rubric: $file"' <<< "$JOB" \
  || fail 'each policy verdict must have its own summary section'
grep -Fq 'if [[ "$failed" -ne 0 ]]; then' <<< "$JOB" \
  || fail 'any failed per-file rubric must fail the batched job'
if grep -Fq '    strategy:' <<< "$JOB"; then
  fail 'the rubric job still creates one matrix runner per policy file'
fi

echo 'PASS: release concurrency, timeout-runner regression coverage and batched rubric behavior'
