#!/usr/bin/env bash
set -euo pipefail

workflow_root="${CI_RUNNER_WORKFLOW_ROOT:-.}"
workflow="$workflow_root/.github/workflows/pr-checks.yml"

python3 - "$workflow" <<'PY'
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
if not path.is_file():
    raise SystemExit(f"FAIL: missing workflow file: {path}")

jobs = {}
current = None
in_jobs = False
for line in path.read_text().splitlines():
    if line == "jobs:":
        in_jobs = True
        continue
    if not in_jobs:
        continue
    match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
    if match:
        current = match.group(1)
        jobs[current] = None
        continue
    if current is not None and line.startswith("    runs-on:"):
        jobs[current] = line.split(":", 1)[1].strip()

if not jobs or any(runner is None for runner in jobs.values()):
    raise SystemExit("FAIL: could not identify every job runner in pr-checks.yml")

# Staging Linux jobs run on self-hosted runners when the Linux ARM repository
# variable is set. Without the variable, and always for fork PRs and for
# hq-core, the job uses the hosted label. Two escape hatches send same-repo
# jobs back to the hosted label without a code change: the HQ_AWS_RUNNERS
# variable set to off (org or repo), and the ci-hosted-runners PR label.
STAGING_SAME_REPO = (
    "github.repository == 'indigoai-us/hq-core-staging' && "
    "(github.event_name != 'pull_request' || "
    "(github.event.pull_request.head.repo.full_name == github.repository && "
    "!contains(github.event.pull_request.labels.*.name, 'ci-hosted-runners'))) && "
    "vars.HQ_AWS_RUNNERS != 'off'"
)


def runner_expr(var: str, hosted: str) -> str:
    return (
        "${{ " + STAGING_SAME_REPO
        + f" && fromJSON(vars.{var} || '\"{hosted}\"') || '{hosted}' " + "}}"
    )


ARM = runner_expr("HQ_STAGING_RUNNER_LINUX_ARM", "ubuntu-24.04-arm")
expected_platform_jobs = {
    # The rubric reads repository secrets and stays on GitHub-hosted runners.
    "codex-pii-rubric": "ubuntu-24.04-arm",
}
errors = []
for job, runner in jobs.items():
    expected = expected_platform_jobs.get(job, ARM)
    if runner != expected:
        errors.append(f"{job}: expected {expected}, found {runner}")
for job in sorted(set(expected_platform_jobs) - set(jobs)):
    errors.append(f"{job}: job is missing")
if errors:
    raise SystemExit("FAIL: unexpected runner labels:\n" + "\n".join(errors))

print(
    f"PASS: {len(jobs)} pr-checks jobs use the expected self-hosted-or-hosted "
    "Linux runner"
)
PY


# A job that reads repository secrets or the workflow token must run on a
# GitHub-hosted label from an explicit allowlist: never a self-hosted or larger
# runner label, never a label list, and never a guarded runs-on expression
# that can resolve to one. Reads are secrets.X, secrets['X'], toJSON(secrets),
# github.token and secrets.GITHUB_TOKEN. Every job in a workflow whose
# top-level keys read one of these counts as reading it.
secret_runner_check='
import re
import sys
from pathlib import Path

READ = re.compile(r"\bsecrets\s*[.\[]|\btoJSON\(\s*secrets\s*\)|\bgithub\.token\b")
# Standard GitHub-hosted labels only. The macOS labels are the standard
# (not -large, not -xlarge) labels in the Available Images table at
# https://github.com/actions/runner-images
HOSTED = {
    "ubuntu-latest", "ubuntu-24.04", "ubuntu-24.04-arm", "ubuntu-22.04",
    "windows-latest",
    "macos-latest", "macos-26", "macos-26-intel", "macos-15", "macos-15-intel",
}
errors, checked = [], 0
for path in sorted(Path(sys.argv[1]).glob("*.yml")):
    lines = [l for l in path.read_text().splitlines() if not l.lstrip().startswith("#")]
    top, jobs, current, in_jobs = [], {}, None, False
    for line in lines:
        if line == "jobs:":
            in_jobs = True
            continue
        if not in_jobs:
            top.append(line)
            continue
        if re.match(r"^\S", line):
            in_jobs = False
            top.append(line)
            continue
        match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
        if match:
            current = match.group(1)
            jobs[current] = []
            continue
        if current is not None:
            jobs[current].append(line)
    top_reads = any(READ.search(l) for l in top)
    for job, body in jobs.items():
        runner = next((l.split(":", 1)[1].strip() for l in body if l.startswith("    runs-on:")), "")
        reads = [l.strip() for l in body if READ.search(l)]
        # Only the public denylist step can receive this secret. The runner
        # condition selects the self-hosted pool only for the staging repo.
        staging = "github.repository == " + chr(39) + "indigoai-us/hq-core-staging" + chr(39)
        public = staging.replace(" == ", " != ")
        denylist_env = "LEAK_SCAN_DENYLIST_YAML: ${{ " + public + " && secrets.LEAK_SCAN_DENYLIST_YAML || " + chr(39)*2 + " }}"
        if (path.name == "pr-checks.yml" and job == "denylist-scan" and not top_reads
                and reads == [denylist_env] and runner.startswith("${{ " + staging + " && ")
                and runner.endswith(" || " + chr(39) + "ubuntu-24.04-arm" + chr(39) + " }}")
                and "        if: " + public in body):
            continue
        if not (top_reads or reads):
            continue
        checked += 1
        label = runner.strip("\x27\"")
        if label not in HOSTED:
            errors.append(f"{path.name} {job}: reads secrets or the token but runs-on is {runner or None}")
if errors:
    raise SystemExit("FAIL: jobs that read secrets or the token must use an allowlisted GitHub-hosted label:\n" + "\n".join(errors))
if not checked:
    raise SystemExit("FAIL: found no jobs that read secrets or the token")
print(f"PASS: {checked} jobs that read secrets or the token use an allowlisted GitHub-hosted label")
'

python3 -c "$secret_runner_check" "$workflow_root/.github/workflows"

# Mutation self-test: one bad job per case must make the check fail, and an
# allowlisted job must pass.
mutation_dir="$(mktemp -d)"
trap 'rm -rf "$mutation_dir"' EXIT
guarded="\${{ vars.HQ_AWS_RUNNERS != '\''off'\'' && fromJSON(vars.HQ_STAGING_RUNNER_LINUX_ARM || '\''\"ubuntu-24.04-arm\"'\'') || '\''ubuntu-24.04-arm'\'' }}"
mutation() {
  local name="$1" runner="$2" read_expr="$3"
  rm -f "$mutation_dir"/*.yml
  printf 'on: push\njobs:\n  probe:\n    runs-on: %s\n    steps:\n      - run: echo hi\n        env:\n          V: ${{ %s }}\n' \
    "$runner" "$read_expr" > "$mutation_dir/probe.yml"
  python3 -c "$secret_runner_check" "$mutation_dir" > /dev/null 2>&1
}
mutation_fail() {
  if mutation "$@"; then
    echo "FAIL: mutation self-test: case $1 was not caught" >&2
    exit 1
  fi
}
mutation_fail bracket-access "$guarded" "secrets['X']"
mutation_fail tojson-secrets "$guarded" "toJSON(secrets)"
mutation_fail github-token "$guarded" "github.token"
mutation_fail github-token-secret "$guarded" "secrets.GITHUB_TOKEN"
mutation_fail larger-runner-label ubuntu-24.04-arm-4core "secrets.X"
mutation_fail self-hosted-ubuntu-shaped ubuntu-self-hosted "secrets.X"
mutation_fail label-list "[self-hosted, linux]" "secrets.X"
mutation_fail dotted-on-guarded "$guarded" "secrets.X"
mutation_fail macos-self-hosted-shaped macos-indigo "secrets.X"
mutation_fail macos-latest-xlarge macos-latest-xlarge "secrets.X"
mutation_fail macos-14-large macos-14-large "secrets.X"
mutation_fail macos-15-xlarge macos-15-xlarge "secrets.X"
mutation_fail macos-26-large macos-26-large "secrets.X"
for hosted in ubuntu-latest ubuntu-24.04 ubuntu-24.04-arm ubuntu-22.04 windows-latest \
  macos-latest macos-26 macos-26-intel macos-15 macos-15-intel; do
  mutation allowlisted "$hosted" "secrets.X" || { echo "FAIL: mutation self-test: allowlisted $hosted was rejected" >&2; exit 1; }
done
echo "PASS: secrets runner check catches 13 mutation cases and accepts the hosted allowlist"

# A job that can land on a self-hosted runner (runs-on is not an allowlisted
# GitHub-hosted label) must hold no write or id-token permission, whether set
# on the job or inherited from the workflow. It must declare permissions at
# one of those levels, because the repository default can differ between
# copies of this file. It must not run actions/github-script, which uses the
# workflow token implicitly.
token_runner_check='
import re
import sys
from pathlib import Path

HOSTED = {
    "ubuntu-latest", "ubuntu-24.04", "ubuntu-24.04-arm", "ubuntu-22.04",
    "windows-latest",
    "macos-latest", "macos-26", "macos-26-intel", "macos-15", "macos-15-intel",
}


def perms(lines, indent):
    """Return (declared, grants) for the permissions key at this indent."""
    key = " " * indent + "permissions:"
    for i, line in enumerate(lines):
        if not line.startswith(key):
            continue
        value = line[len(key):].split("#")[0].strip()
        if value == "{}" or value == "read-all":
            return True, []
        if value:
            return True, [value]
        grants = []
        for sub in lines[i + 1:]:
            if not sub.startswith(" " * (indent + 2)) or not sub.strip():
                break
            name, _, level = sub.strip().partition(":")
            name, level = name.strip(), level.split("#")[0].strip()
            if level == "write" or name == "id-token":
                grants.append(f"{name}: {level}")
        return True, grants
    return False, []


errors, checked = [], 0
for path in sorted(Path(sys.argv[1]).glob("*.yml")):
    lines = [l for l in path.read_text().splitlines() if not l.lstrip().startswith("#")]
    top, jobs, current, in_jobs = [], {}, None, False
    for line in lines:
        if line == "jobs:":
            in_jobs = True
            continue
        if not in_jobs:
            top.append(line)
            continue
        if re.match(r"^\S", line):
            in_jobs = False
            top.append(line)
            continue
        match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
        if match:
            current = match.group(1)
            jobs[current] = []
            continue
        if current is not None:
            jobs[current].append(line)
    top_declared, top_grants = perms(top, 0)
    for job, body in jobs.items():
        runner = next((l.split(":", 1)[1].strip() for l in body if l.startswith("    runs-on:")), "")
        if runner.strip("\x27\"") in HOSTED:
            continue
        checked += 1
        job_declared, job_grants = perms(body, 4)
        if not (job_declared or top_declared):
            errors.append(f"{path.name} {job}: can land self-hosted and declares no permissions")
        for grant in (job_grants if job_declared else top_grants):
            errors.append(f"{path.name} {job}: can land self-hosted and holds {grant}")
        if any("actions/github-script" in l for l in body):
            errors.append(f"{path.name} {job}: can land self-hosted and runs actions/github-script")
if errors:
    raise SystemExit("FAIL: self-hostable jobs must hold read-only tokens:\n" + "\n".join(errors))
if not checked and "--require-jobs" in sys.argv:
    raise SystemExit("FAIL: found no self-hostable jobs")
print(f"PASS: {checked} self-hostable jobs hold read-only tokens and run no github-script")
'

python3 -c "$token_runner_check" "$workflow_root/.github/workflows" --require-jobs

token_mutation() {
  local top_perms="$1" job_perms="$2" runner="$3" step="$4"
  rm -f "$mutation_dir"/*.yml
  printf 'on: push\n%s\njobs:\n  probe:\n    runs-on: %s\n%s\n    steps:\n%s\n' \
    "$top_perms" "$runner" "$job_perms" "$step" > "$mutation_dir/probe.yml"
  python3 -c "$token_runner_check" "$mutation_dir" > /dev/null 2>&1
}
token_fail() {
  local label="$1"; shift
  if token_mutation "$@"; then
    echo "FAIL: token mutation self-test: case $label was not caught" >&2
    exit 1
  fi
}
run_step='      - run: echo hi'
script_step='      - uses: actions/github-script@v7'
read_top=$'permissions:\n  contents: read'
token_fail inherited-write $'permissions:\n  contents: read\n  pull-requests: write' "" "$guarded" "$run_step"
token_fail job-write "$read_top" $'    permissions:\n      contents: write' "$guarded" "$run_step"
token_fail inherited-id-token $'permissions:\n  id-token: write' "" "$guarded" "$run_step"
token_fail job-id-token-read "$read_top" $'    permissions:\n      id-token: read' "$guarded" "$run_step"
token_fail write-all "permissions: write-all" "" "$guarded" "$run_step"
token_fail no-permissions "" "" "$guarded" "$run_step"
token_fail github-script "$read_top" "" "$guarded" "$script_step"
token_fail github-script-larger-label "$read_top" "" ubuntu-24.04-arm-4core "$script_step"
token_mutation "$read_top" "" "$guarded" "$run_step" \
  || { echo "FAIL: token mutation self-test: a read-only self-hostable job was rejected" >&2; exit 1; }
token_mutation $'permissions:\n  pull-requests: write' "" ubuntu-latest "$script_step" \
  || { echo "FAIL: token mutation self-test: a hosted job with a write token was rejected" >&2; exit 1; }
token_mutation $'permissions:\n  pull-requests: write' $'    permissions:\n      contents: read' "$guarded" "$run_step" \
  || { echo "FAIL: token mutation self-test: a job-level read override was rejected" >&2; exit 1; }
echo "PASS: token check catches 8 mutation cases and accepts read-only and hosted jobs"
