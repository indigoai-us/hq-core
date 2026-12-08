# Assert the retained PR and release workflow triggers and runner guards.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
PR_CHECKS="$ROOT/.github/workflows/pr-checks.yml"
CODEX_WIN="$ROOT/.github/workflows/codex-windows-hooks.yml"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# Top-level `on:` block (from `on:` to the next top-level key).
on_block() {
  awk '
    /^on:[[:space:]]*$/ { in_on=1; next }
    in_on && /^[^[:space:]#]/ { exit }
    in_on { print }
  ' "$1"
}

# --- pr-checks triggers and job reachability --------------------------------
PR_ON="$(on_block "$PR_CHECKS")"
[[ -n "$PR_ON" ]] || fail 'could not read the pr-checks on: block'
# A push condition may appear only as the staging release-tag clause (only in
# denylist-scan) or as the staging main-push clause.
TAG_CLAUSE="(github.event_name == 'push' && startsWith(github.ref, 'refs/tags/v') && github.repository == 'indigoai-us/hq-core-staging')"
MAIN_CLAUSE="(github.event_name == 'push' && github.ref == 'refs/heads/main' && github.repository == 'indigoai-us/hq-core-staging')"
push_lines="$(grep -F "github.event_name == 'push'" "$PR_CHECKS" || true)"
[[ -n "$push_lines" ]] || fail 'expected the staging release-tag clause in pr-checks'
while IFS= read -r line; do
  grep -Fq -e "$TAG_CLAUSE" -e "$MAIN_CLAUSE" <<< "$line" \
    || fail "push condition outside the staging release-tag and main-push clauses: $line"
  [[ "$(grep -Fo "github.event_name == 'push'" <<< "$line" | wc -l | tr -d ' ')" == "$(( $(grep -Fo "$TAG_CLAUSE" <<< "$line" | wc -l | tr -d ' ') + $(grep -Fo "$MAIN_CLAUSE" <<< "$line" | wc -l | tr -d ' ') ))" ]] \
    || fail "push condition outside the staging release-tag and main-push clauses: $line"
done <<< "$push_lines"
tag_jobs="$(awk -v clause="$TAG_CLAUSE" '
  /^jobs:/ { in_jobs=1; next }
  in_jobs && /^  [[:alnum:]_-]+:[[:space:]]*$/ { job=$1; sub(/:$/, "", job); next }
  in_jobs && index($0, clause) { print job }
' "$PR_CHECKS" | sort -u | tr '\n' ' ')"
[[ "$tag_jobs" == 'denylist-scan ' ]] \
  || fail "unexpected jobs keyed on release tags: $tag_jobs"

python3 - "$PR_CHECKS" <<'PY'
import itertools
import re
import sys

try:
    import yaml
except ImportError as exc:
    raise SystemExit("FAIL: pr-checks-minimal-actions requires PyYAML") from exc

workflow = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
failures = []

triggers = workflow.get(True, workflow.get("on"))
if not isinstance(triggers, dict):
    raise SystemExit("FAIL: pr-checks on: must be a mapping")
if sorted(triggers) != ["merge_group", "pull_request", "push", "schedule", "workflow_dispatch"]:
    failures.append(f"pr-checks triggers must be exactly merge_group, pull_request, push, schedule, workflow_dispatch; got {sorted(triggers)}")
if triggers.get("merge_group") != {"types": ["checks_requested"]}:
    failures.append(f"pr-checks merge_group must be types: [checks_requested] only; got {triggers.get('merge_group')}")
if triggers.get("push") != {"branches": ["main"], "tags": ["v*", "!v*-*"]}:
    failures.append(f"pr-checks push must be main plus stable v* tags only (branches: [main], tags: ['v*', '!v*-*']), with no paths; got {triggers.get('push')}")


def tag_triggers(patterns, tag):
    # GitHub filter semantics: * matches any run of characters except '/',
    # patterns apply in order, a '!' pattern excludes, and the last match wins.
    matched = False
    for pattern in patterns:
        negate = pattern.startswith("!")
        body = pattern[1:] if negate else pattern
        rx = "".join("[^/]*" if ch == "*" else re.escape(ch) for ch in body)
        if re.fullmatch(rx, tag):
            matched = not negate
    return matched


push_tags = (triggers.get("push") or {}).get("tags") or []
for tag, want in (("v1.2.3", True), ("v16.0.31", True),
                  ("v1.2.3-beta.1", False), ("v16.0.31-beta.19", False), ("v1.2.3-rc.1", False),
                  ("release-1", False)):
    if tag_triggers(push_tags, tag) != want:
        failures.append(f"tag {tag} must {'start' if want else 'not start'} pr-checks; push tags are {push_tags}")
schedule = triggers.get("schedule") or []
if len(schedule) != 1 or not re.fullmatch(r"\d+ \d+ \* \* \*", str(schedule[0].get("cron", ""))):
    failures.append(f"pr-checks must have exactly one nightly cron schedule; got {schedule}")
pr = triggers.get("pull_request") or {}
if pr.get("branches") != ["main"]:
    failures.append("pull_request must stay limited to PRs against main")

REQUIRED = set("""auto-acl-share-hooks auto-checkpoint-cmds collect-policy-changes
core-write-protection denylist-scan dm-people-resolve git-mutation-guard
install-deps policy-rationale-scan provenance-stripped public-frontmatter-revalidate
settings-local-not-ignored skill-command-refs users-path-tripwire vendor-public-ok
prefer-native-capabilities""".split())
STRIPPED = set("""knowledge-repo-glob-shells resumework-timing-linux provider-adapter-contract
hook-helper-forwarders company-jobs shell-smoke-windows shell-smoke-macos
codex-windows-hook-launcher""".split())
WARN_ONLY = set("""hook-dispatcher-contract hook-dispatcher-contract-2
hook-dispatcher-contract-3 outpost-instance-token-argv credential-and-tenant-guards""".split())
BLOCKING = set("""denylist-scan settings-local-not-ignored
codex-pii-rubric policy-rationale-scan provenance-stripped
vendor-public-ok public-frontmatter-revalidate""".split())
jobs = workflow["jobs"]
for name, job in jobs.items():
    if name in STRIPPED or re.fullmatch(r"linux-checks-[1-9]|autosave-failure-visibility.*", name):
        failures.append(f"stripped job {name} must stay out of pr-checks")
    if name in BLOCKING and (
        job.get("continue-on-error") or any(
            step.get("continue-on-error") or "--warn" in step.get("run", "")
            for step in job.get("steps", [])
        )
    ):
        failures.append(f"{name} must report failures")
for name in WARN_ONLY:
    job = jobs.get(name, {})
    if "continue-on-error" in job or any(
        step.get("continue-on-error") is not True for step in job.get("steps", [])
    ):
        failures.append(f"{name} must report advisory failures at the step level")

def require_runs(job_name, commands):
    runs = {step.get("run") for step in jobs.get(job_name, {}).get("steps", [])
            if step.get("if") is None}
    for command in commands:
        if command not in runs:
            failures.append(f"{job_name} must run {command}")

require_runs("denylist-scan", (
    "bash .leak-scan/scan.sh instance-artifacts",
    "bash core/scripts/tests/leak-scan-instance-artifacts.test.sh",
))
require_runs("credential-and-tenant-guards", (
    f"bash core/scripts/tests/{test}" for test in (
        "session-scope-capability.test.sh",
        "handoff-journal-company-scope.test.sh",
        "import-context-redact.test.sh",
    )
))

# Secret-guard hook tests that moved to core/scripts/ci/local-guard-checks.sh
# (2026-12-04). Each stays in pr-checks, paused with `if: ${{ false }}` and
# never deleted, and the local manifest runs the same command.
import os
MOVED_STEPS = {
    "settings-local-not-ignored": ("gitignore-secret-paths",),
    "git-mutation-guard": ("env-file-guard-large-content",),
    "hook-dispatcher-contract-2": ("credential-read-guard", "credential-read-guard-windows-backslash",
                                   "credential-read-guard-time-budget"),
    "hook-dispatcher-contract-3": ("redact-credential-output",),
    "credential-and-tenant-guards": ("detect-secrets-file-tools", "detect-secrets-escape-hardening",
                                     "detect-secrets-no-value-leak"),
    "core-write-protection-3": ("block-agent-secrets-reveal",),
}
MOVED_JOBS = ("hook-dispatcher-contract", "hq-cowork-mcp-secret-guard")
PAUSED = "${{ false }}"
manifest_path = os.path.join(os.path.dirname(sys.argv[1]), "..", "..", "core", "scripts", "ci",
                             "local-guard-checks.tsv")
try:
    manifest_cmds = {row.split("\t")[3] for row in open(manifest_path, encoding="utf-8").read().splitlines()
                     if row and not row.startswith("#") and row.count("\t") in (3, 4)}
except OSError:
    manifest_cmds = set()
    failures.append(f"local guard manifest missing: {manifest_path}")


def in_manifest(command):
    # Exact, or split into shard rows: the same command behind a shard
    # setting (CRED_GUARD_SHARD=i/n, HQ_TEST_SHARD=i/n, or for the fast-path
    # test CRED_GUARD_FASTPATH_PART=corpus:i/n plus one =extra row). The shard
    # rows must cover 0..n-1 of one n. local-guard-checks.sh --parity proves
    # case-level coverage; this pins that no shard row is missing.
    shards, extra = [], False
    for c in manifest_cmds:
        if c == command:
            return True
        m = re.fullmatch(r"((?:[A-Z_]+=\S+ )+)" + re.escape(command), c)
        if not m:
            continue
        s = re.search(r"(?:CRED_GUARD_SHARD=|HQ_TEST_SHARD=|CRED_GUARD_FASTPATH_PART=corpus:)(\d+)/(\d+)", m.group(1))
        if s:
            shards.append((int(s.group(1)), int(s.group(2))))
        elif "CRED_GUARD_FASTPATH_PART=extra" in m.group(1):
            extra = True
    counts = {n for _, n in shards}
    if len(counts) != 1:
        return False
    n = counts.pop()
    complete = sorted(i for i, _ in shards) == list(range(n))
    if command.endswith("credential-read-guard-fastpath.test.sh"):
        return complete and extra
    return complete


for job_name, tests in MOVED_STEPS.items():
    steps = jobs.get(job_name, {}).get("steps", [])
    for test in tests:
        command = f"bash core/scripts/tests/{test}.test.sh"
        found = [s for s in steps if s.get("run") == command]
        if not found:
            failures.append(f"{job_name} must keep the paused step for {command} (pause, never delete)")
        elif any(s.get("if") != PAUSED for s in found):
            failures.append(f"{job_name} step {command} must be paused with if: {PAUSED} (it runs locally)")
        if not in_manifest(command):
            failures.append(f"local-guard-checks.tsv must run {command}")
for job_name in MOVED_JOBS:
    if job_name not in jobs:
        failures.append(f"moved job {job_name} must stay in pr-checks, paused")
    elif jobs[job_name].get("if") != PAUSED:
        failures.append(f"moved job {job_name} must be paused with if: {PAUSED} (it runs locally)")
if not in_manifest("bash core/scripts/tests/credential-read-guard-fastpath.test.sh"):
    failures.append("local-guard-checks.tsv must run credential-read-guard-fastpath.test.sh")

git_guard = jobs.get("git-mutation-guard", {})
if git_guard.get("continue-on-error") or any(
    step.get("continue-on-error") is not True
    for step in git_guard.get("steps", [])
    if step.get("run")
):
    failures.append("git-mutation-guard must report advisory failures at the step level")
for name in REQUIRED | WARN_ONLY | BLOCKING:
    if name not in jobs:
        failures.append(f"job {name} is missing (do not rename or remove it)")
    elif jobs[name].get("name", name) != name:
        failures.append(f"job {name} must keep its check name")

# A required check split into parallel shards stays the required gate: it
# `needs` its `<name>-N` shard jobs and passes only when all of them passed.
# Each shard runs wherever the gate runs, the nightly schedule included.
REQUIRED_SHARDS = set()
for name in REQUIRED:
    needs = (jobs.get(name) or {}).get("needs") or []
    if isinstance(needs, str):
        needs = [needs]
    shards = {n for n in needs if re.fullmatch(re.escape(name) + r"-\d+", str(n))}
    for shard in sorted(shards):
        if shard not in jobs:
            failures.append(f"required gate {name} needs missing shard {shard}")
    if shards and "always()" not in str(jobs[name].get("if", "")):
        failures.append(f"required gate {name} must run with always() so a failed shard reds it")
    REQUIRED_SHARDS |= shards

# An always() aggregate gate decides pass/fail from its legs' results. Each job
# in its needs must be read as needs.<leg>.result, or a failed leg that the
# script never reads leaves the gate green.
for name, job in jobs.items():
    needs = job.get("needs") or []
    if isinstance(needs, str):
        needs = [needs]
    if not needs or "always()" not in str(job.get("if", "")):
        continue
    script = "\n".join(str(step.get("run", "")) for step in job.get("steps", []))
    for leg in needs:
        if f"needs.{leg}.result" not in script:
            failures.append(f"aggregate gate {name} never checks needs.{leg}.result")

EVENTS = {
    "pr_ready": {"event_name": "pull_request", "draft": False, "ref": "refs/pull/1/merge"},
    # A same-repository draft on staging (lands on the self-hosted pool).
    "pr_draft": {"event_name": "pull_request", "draft": True, "ref": "refs/pull/1/merge"},
    # Drafts that would land on a GitHub-hosted runner: none may run.
    "pr_draft_fork": {"event_name": "pull_request", "draft": True, "ref": "refs/pull/1/merge",
                      "head": "someone/hq-core-staging"},
    "pr_draft_aws_off": {"event_name": "pull_request", "draft": True, "ref": "refs/pull/1/merge",
                         "aws": "off"},
    "pr_draft_hosted_label": {"event_name": "pull_request", "draft": True, "ref": "refs/pull/1/merge",
                              "labels": {"ci-hosted-runners": True}},
    # Unset runner variable: runs-on falls back to a GitHub-hosted label.
    "pr_draft_arm_unset": {"event_name": "pull_request", "draft": True, "ref": "refs/pull/1/merge",
                           "arm": None},
    "pr_draft_hq_core": {"event_name": "pull_request", "draft": True, "ref": "refs/pull/1/merge",
                         "repo": "indigoai-us/hq-core"},
    # A ready fork PR still runs (on the hosted fallback; the runs-on
    # evaluation below pins that a fork never gets the self-hosted label).
    "pr_ready_fork": {"event_name": "pull_request", "draft": False, "ref": "refs/pull/1/merge",
                      "head": "someone/hq-core-staging"},
    "dispatch": {"event_name": "workflow_dispatch", "draft": None, "ref": "refs/heads/main"},
    "schedule": {"event_name": "schedule", "draft": None, "ref": "refs/heads/main"},
    # The post-merge run of the checks deferred off staging PRs.
    "push_main": {"event_name": "push", "draft": None, "ref": "refs/heads/main"},
    # The trigger filters other branches out; evaluate one anyway so a
    # condition cannot depend on it.
    "push_branch": {"event_name": "push", "draft": None, "ref": "refs/heads/feature"},
    # The promoted copy on hq-core: its main push must run nothing, and its
    # promotion PR (the release gate) runs the deferred checks too.
    "push_main_hq_core": {"event_name": "push", "draft": None, "ref": "refs/heads/main",
                          "repo": "indigoai-us/hq-core"},
    "pr_ready_hq_core": {"event_name": "pull_request", "draft": False, "ref": "refs/pull/1/merge",
                         "repo": "indigoai-us/hq-core"},
    "push_tag": {"event_name": "push", "draft": None, "ref": "refs/tags/v16.0.31"},
    "push_tag_hq_core": {"event_name": "push", "draft": None, "ref": "refs/tags/v16.0.31",
                         "repo": "indigoai-us/hq-core"},
    # The file is promoted to hq-core unchanged and the nightly fires there
    # too. Staging's nightly covers the same tree, so on hq-core the schedule
    # must reach nothing (owner decision 2026-11-02).
    "schedule_hq_core": {"event_name": "schedule", "draft": None, "ref": "refs/heads/main",
                         "repo": "indigoai-us/hq-core"},
}
KNOWN = {
    "github.event_name": lambda e: repr(e["event_name"]),
    "github.event.pull_request.draft": lambda e: repr(e["draft"]),
    "github.ref": lambda e: repr(e["ref"]),
    "github.repository": lambda e: repr(e.get("repo", "indigoai-us/hq-core-staging")),
    # Same-repository PR unless the event names a fork head.
    "github.event.pull_request.head.repo.full_name": lambda e: repr(
        e.get("head", e.get("repo", "indigoai-us/hq-core-staging"))),
    "vars.HQ_AWS_RUNNERS": lambda e: repr(e.get("aws", "")),
    # Set by default. Unset (None) renders as '': GitHub coerces null and ''
    # both to 0, so an unset variable compares equal to ''.
    "vars.HQ_STAGING_RUNNER_LINUX_ARM": lambda e: repr(
        "" if e.get("arm", '"ubuntu-24.04-arm"') is None else e.get("arm", '"ubuntu-24.04-arm"')),
}
# Anything that depends on another job's result, outputs, or PR labels is a
# free boolean: "reachable" means some combination lets the job run.
FREE = re.compile(
    r"(?:needs(?:\[['\"][\w-]+['\"]\]|\.[\w-]+)\.(?:result|outputs\.[\w-]+)\s*(?:==|!=)\s*'[^']*')"
    r"|contains\(github\.event\.pull_request\.labels\.\*\.name,\s*'[^']*'\)"
)


def compile_if(expr):
    if expr is None:
        return lambda env, free: True, []
    text = str(expr).strip()
    if text.startswith("${{") and text.endswith("}}"):
        text = text[3:-2]
    text = " ".join(text.split())
    frees = []

    def free_sub(match):
        frees.append(match.group(0))
        return f" F[{len(frees) - 1}] "

    text = FREE.sub(free_sub, text)
    text = text.replace("always()", "True").replace("!cancelled()", "True").replace("cancelled()", "False")
    text = re.sub(r"startsWith\(", "starts_with(", text)
    text = text.replace("&&", " and ").replace("||", " or ")
    text = re.sub(r"!(?!=)", " not ", text)
    text = text.replace("true", "True").replace("false", "False")
    for key in sorted(KNOWN, key=len, reverse=True):
        text = text.replace(key, "{" + key + "}")
    leftover = re.findall(r"(?<![{\w.])(?:github|needs|inputs|env|vars)\.[\w.\[\]'*-]+", text)
    if leftover:
        raise SystemExit(f"FAIL: unsupported expression term(s) {leftover} in: {expr}")
    code = text

    def run(env, free):
        src = code
        for key, fmt in KNOWN.items():
            src = src.replace("{" + key + "}", fmt(env))
        return bool(eval(src, {"F": free, "starts_with": lambda a, b: str(a).startswith(b)}))

    return run, frees


LABEL_FREE = re.compile(r"contains\(github\.event\.pull_request\.labels\.\*\.name,\s*'([^']*)'\)")


def reachable(job, env):
    # A label the event pins (env["labels"]) is fixed; every other free term
    # ranges over True and False.
    fn, frees = compile_if(job.get("if"))
    pinned = env.get("labels", {})
    choices = []
    for term in frees:
        m = LABEL_FREE.fullmatch(term)
        if m and m.group(1) in pinned:
            choices.append([pinned[m.group(1)]])
        else:
            choices.append([True, False])
    return any(fn(env, list(combo)) for combo in itertools.product(*choices))


# A staging Linux job may pick a self-hosted label from a repository variable,
# but its hosted fallback (the label used on hq-core, on fork PRs and when the
# variable is unset) must be a GitHub-hosted Ubuntu label.
HOSTED_FALLBACK = re.compile(r"^\$\{\{ .* \|\| '(ubuntu-[\w.-]+)' \}\}$")


def is_linux(job):
    runner = str(job.get("runs-on", ""))
    return runner.startswith("ubuntu") or bool(HOSTED_FALLBACK.match(runner))


linux = {n for n, j in jobs.items() if is_linux(j)}
self_hosted = {n for n, j in jobs.items() if HOSTED_FALLBACK.match(str(j.get("runs-on", "")))}
for name, job in jobs.items():
    reach = {ev: reachable(job, env) for ev, env in EVENTS.items()}
    # Drafts: a same-repository staging draft runs exactly the self-hosted
    # jobs a ready staging PR runs. A draft that would land on a GitHub-hosted
    # runner (fork, hq-core, the ci-hosted-runners label, HQ_AWS_RUNNERS off,
    # the runner variable unset)
    # runs nothing, and GitHub-hosted jobs skip every draft.
    if name in self_hosted and reach["pr_ready"] and name != "denylist-scan":
        if not reach["pr_draft"]:
            failures.append(f"self-hosted job {name} must run on a same-repository draft PR")
    elif reach["pr_draft"]:
        failures.append(f"{name} must not run on draft PRs (GitHub-hosted, or not a staging PR job)")
    for ev in ("pr_draft_fork", "pr_draft_aws_off", "pr_draft_hosted_label", "pr_draft_arm_unset",
               "pr_draft_hq_core"):
        if reach[ev]:
            failures.append(f"{name} must not run on {ev} (it would use a GitHub-hosted runner)")
    if reach["pr_ready"] and not reach["pr_ready_fork"]:
        failures.append(f"{name} must still run on a ready fork PR (on the hosted fallback)")
    if reach["push_branch"]:
        failures.append(f"{name} must not run on a push to a branch other than main")
    if reach["push_main_hq_core"]:
        failures.append(f"{name} must not run on an hq-core main push")
    if reach["push_main"]:
        failures.append(f"{name} must not run on a main push")
    if reach["push_tag_hq_core"]:
        failures.append(f"{name} must not run on an hq-core tag push")
    if reach["schedule_hq_core"]:
        failures.append(f"{name} must not run on the hq-core copy of the nightly schedule")
    if reach["push_tag"] and name not in {"denylist-scan"}:
        failures.append(f"{name} must not run on release tags")
    if name in REQUIRED or name in REQUIRED_SHARDS:
        for ev in ("pr_ready", "dispatch", "schedule"):
            if not reach[ev]:
                failures.append(f"required check {name} must run on {ev}")
        if name == "denylist-scan" and not reach["push_tag"]:
            failures.append("denylist-scan must run on release tags")
    else:
        if name not in linux:
            failures.append(f"non-required job {name} must run on Linux")
        staging_job = reach["pr_ready"]
        if name in self_hosted and staging_job and not reach["schedule"]:
            failures.append(f"self-hosted job {name} must run on the staging schedule (the nightly runs the full set)")
        if name not in self_hosted and reach["schedule"]:
            failures.append(f"GitHub-hosted job {name} must not run on the schedule")
        if not staging_job and reach["schedule"]:
            failures.append(f"hq-core-only job {name} must not run on the schedule")

if failures:
    for message in failures:
        print(f"FAIL: {message}", file=sys.stderr)
    raise SystemExit(1)
print("PASS: retained pr-checks jobs and reachability")
PY

# HQ_*_RUNNER* variables only in the guarded staging runs-on form: staging
# repo only, never a fork PR, and a GitHub-hosted Linux fallback.
guard="\${{ github.repository == 'indigoai-us/hq-core-staging' && (github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository) && "
# The Linux ARM jobs (the AWS runner pool) also honor two escape hatches: the
# HQ_AWS_RUNNERS variable set to off, and the ci-hosted-runners PR label.
aws_guard="\${{ github.repository == 'indigoai-us/hq-core-staging' && (github.event_name != 'pull_request' || (github.event.pull_request.head.repo.full_name == github.repository && !contains(github.event.pull_request.labels.*.name, 'ci-hosted-runners'))) && vars.HQ_AWS_RUNNERS != 'off' && "
# The manual Windows workflow has its own runner assertion below.
runner_lines="$(grep --exclude=codex-windows-hooks.yml -RhE 'HQ_[A-Z0-9_]*RUNNER' "$ROOT/.github/workflows" | sed -E 's/^ +//')"
[[ -n "$runner_lines" ]] || fail 'expected staging runs-on lines that read the runner variables'
# A job `if:` may read HQ_AWS_RUNNERS only inside the exact same-repository
# draft clause, which repeats the aws_guard terms so a draft runs only where
# the job lands on the self-hosted pool. Any other runner-variable use in an
# `if:` still fails below.
draft_clause="(github.repository == 'indigoai-us/hq-core-staging' && github.event.pull_request.head.repo.full_name == github.repository && !contains(github.event.pull_request.labels.*.name, 'ci-hosted-runners') && vars.HQ_AWS_RUNNERS != 'off' && vars.HQ_STAGING_RUNNER_LINUX_ARM != '')"
draft_if_lines=0
while IFS= read -r line; do
  if [[ "$line" == "if: "* ]] && grep -Fq -e "$draft_clause" <<< "$line"; then
    # The hq-core-only jobs keep their ready-only condition: the staging draft
    # clause can never be true there.
    grep -Fq "github.repository == 'indigoai-us/hq-core')" <<< "$line" \
      && fail "an hq-core-only job must not carry the staging draft clause: $line"
    rest="${line//"$draft_clause"/}"
    if ! grep -Eq 'HQ_[A-Z0-9_]*RUNNER' <<< "$rest"; then
      draft_if_lines=$((draft_if_lines + 1))
      continue
    fi
  fi
  case "$line" in
    "runs-on: ${aws_guard}fromJSON(vars.HQ_STAGING_RUNNER_LINUX_ARM || '\"ubuntu-24.04-arm\"') || 'ubuntu-24.04-arm' }}") ;;
    "runs-on: ${guard}fromJSON(vars.HQ_STAGING_RUNNER_LINUX || '\"ubuntu-latest\"') || 'ubuntu-latest' }}") ;;
    "runs-on: ${guard}matrix.os == 'ubuntu-latest' && fromJSON(vars.HQ_STAGING_RUNNER_LINUX || '\"ubuntu-latest\"') || matrix.os }}") ;;
    "runs-on: ${aws_guard}matrix.os == 'ubuntu-latest' && fromJSON(vars.HQ_STAGING_RUNNER_LINUX_ARM || '\"ubuntu-latest\"') || matrix.os }}") ;;
    *) fail "runner variable used outside the guarded staging runs-on form: $line" ;;
  esac
done <<< "$runner_lines"
[[ "$draft_if_lines" -gt 0 ]] || fail 'expected job if: lines with the same-repository draft clause'

# Evaluate every guarded runs-on line. A fork PR (head.repo.fork true, head
# repo outside the staging repo) and hq-core must always get the hosted label,
# even with the variable set. Same-repo staging events get the variable's
# value, whether it holds a JSON array or a JSON string.
python3 - "$ROOT/.github/workflows" <<'PY'
import json
import os
import re
import sys

wf_dir = sys.argv[1]
STAGING = "indigoai-us/hq-core-staging"
TOKEN = re.compile(r"\s*(?:('(?:[^']|'')*')|(&&|\|\||==|!=|!|\(|\))|([A-Za-z_][\w.-]*))")


def evaluate(expr, ctx):
    body = expr.strip()
    if not (body.startswith("${{") and body.endswith("}}")):
        raise SystemExit(f"FAIL: runs-on is not a single expression: {expr}")
    body = body[3:-2].replace(
        "contains(github.event.pull_request.labels.*.name, 'ci-hosted-runners')",
        "pr_has_ci_hosted_runners_label")
    out, pos = [], 0
    while pos < len(body):
        m = TOKEN.match(body, pos)
        if not m or m.end() == pos:
            if body[pos:].strip():
                raise SystemExit(f"FAIL: cannot parse runs-on at {body[pos:]!r}: {expr}")
            break
        pos = m.end()
        lit, op, ident = m.groups()
        if lit is not None:
            out.append(repr(lit[1:-1].replace("''", "'")))
        elif op:
            out.append({"&&": " and ", "||": " or ", "!": " not "}.get(op, f" {op} "))
        elif ident == "fromJSON":
            out.append("from_json")
        elif ident in ctx:
            out.append(repr(ctx[ident]))
        elif ident.startswith("vars."):
            out.append(repr(""))
        else:
            raise SystemExit(f"FAIL: unexpected term {ident} in runs-on: {expr}")
    return eval("".join(out), {"from_json": json.loads, "__builtins__": {}})


def context(repo, event, fork, var_value, var_name, matrix_os, hosted_label=False, aws_switch=None):
    ctx = {
        "github.repository": repo,
        "github.event_name": event,
        "matrix.os": matrix_os,
        "pr_has_ci_hosted_runners_label": hosted_label and event == "pull_request",
    }
    if aws_switch is not None:
        ctx["vars.HQ_AWS_RUNNERS"] = aws_switch
    if event == "pull_request":
        ctx["github.event.pull_request.head.repo.full_name"] = (
            "someone/hq-core-staging" if fork else repo)
        ctx["github.event.pull_request.head.repo.fork"] = fork
    else:
        ctx["github.event.pull_request.head.repo.full_name"] = ""
        ctx["github.event.pull_request.head.repo.fork"] = ""
    if var_value is not None:
        ctx[f"vars.{var_name}"] = var_value
    return ctx


ARRAY = ["self-hosted", "linux", "x64"]
VALUES = {"unset": None, "array": json.dumps(ARRAY), "string": json.dumps("custom-label")}
failures, checked = [], 0
for name in sorted(os.listdir(wf_dir)):
    if not name.endswith(".yml") or name == "codex-windows-hooks.yml":
        continue
    for line in open(os.path.join(wf_dir, name), encoding="utf-8"):
        m = re.match(r"^\s*runs-on: (\$\{\{.*\}\})\s*$", line)
        if not m or "HQ_STAGING_RUNNER" not in m.group(1):
            continue
        expr = m.group(1)
        var = re.search(r"vars\.(HQ_STAGING_RUNNER_[A-Z_]+)", expr).group(1)
        matrix = "matrix.os" in expr
        hosted_label = None if matrix else re.search(r"\|\| '([\w.-]+)' \}\}$", expr).group(1)
        for os_label in (["ubuntu-latest", "macos-latest", "windows-latest"] if matrix else [None]):
            hosted = os_label if matrix else hosted_label
            linux = not matrix or os_label == "ubuntu-latest"
            for key, value in VALUES.items():
                want_self = {"unset": hosted, "array": ARRAY, "string": "custom-label"}[key]
                cases = [
                    (STAGING, "pull_request", False, want_self if linux else hosted),
                    (STAGING, "push", False, want_self if linux else hosted),
                    (STAGING, "workflow_dispatch", False, want_self if linux else hosted),
                    (STAGING, "pull_request", True, hosted),
                    ("indigoai-us/hq-core", "push", False, hosted),
                    ("indigoai-us/hq-core", "pull_request", False, hosted),
                ]
                for repo, event, fork, want in cases:
                    got = evaluate(expr, context(repo, event, fork, value, var, os_label))
                    checked += 1
                    if got != want:
                        failures.append(
                            f"{name}: {repo} {event} fork={fork} {var}={key} matrix.os={os_label}: "
                            f"expected {want!r}, got {got!r}")
                if "HQ_AWS_RUNNERS" not in expr:
                    continue
                # Escape hatches: HQ_AWS_RUNNERS=off on any event, or the
                # ci-hosted-runners label on a PR, sends staging jobs to the
                # hosted label even with the runner variable set. Any other
                # switch value keeps the variable's runner. A matrix job's
                # macOS and Windows legs keep their hosted label either way.
                want_on = want_self if linux else hosted
                hatch_cases = [
                    ("pull_request", True, None, hosted),
                    ("pull_request", False, "off", hosted),
                    ("push", False, "off", hosted),
                    ("workflow_dispatch", False, "off", hosted),
                    ("pull_request", False, "on", want_on),
                    ("push", False, "on", want_on),
                ]
                for event, label, switch, want in hatch_cases:
                    got = evaluate(expr, context(STAGING, event, False, value, var, os_label, label, switch))
                    checked += 1
                    if got != want:
                        failures.append(
                            f"{name}: hatch {event} label={label} HQ_AWS_RUNNERS={switch} {var}={key}: "
                            f"expected {want!r}, got {got!r}")
if not checked:
    failures.append("no guarded runs-on lines were evaluated")
if failures:
    for message in failures:
        print(f"FAIL: {message}", file=sys.stderr)
    raise SystemExit(1)
print(f"PASS: guarded runs-on evaluation ({checked} cases; fork PRs and hq-core stay hosted)")
PY

# No other pr-checks job may use a GitHub-hosted macOS or Windows runner.
hosted_platform_jobs="$(awk '
  /^jobs:/ { in_jobs=1; next }
  in_jobs && /^  [[:alnum:]_-]+:[[:space:]]*$/ { job=$1; sub(/:$/, "", job); next }
  in_jobs && /^    runs-on:/ && /(macos|windows)-/ { print job }
' "$PR_CHECKS" | sort | tr '\n' ' ')"
[[ "$hosted_platform_jobs" == '' ]] \
  || fail "unexpected hosted macOS/Windows jobs in pr-checks: $hosted_platform_jobs"

# --- codex-windows-hooks: manual dispatch only -----------------------------
python3 - "$CODEX_WIN" <<'PYTEST'
import sys

import yaml

workflow = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
triggers = workflow.get(True, workflow.get("on"))
if triggers != {"workflow_dispatch": None}:
    raise SystemExit(f"FAIL: codex-windows-hooks must run only on manual dispatch; got {triggers}")
for job_id, job in workflow["jobs"].items():
    if "windows-latest" in str(job["runs-on"]).lower():
        raise SystemExit(f"FAIL: codex-windows-hooks job {job_id} uses hosted windows-latest")
runner = workflow["jobs"]["real-codex"]["runs-on"]
if runner != "${{ fromJSON(vars.HQ_STAGING_RUNNER_WINDOWS) }}":
    raise SystemExit(f"FAIL: codex-windows-hooks must require HQ_STAGING_RUNNER_WINDOWS; got {runner}")
print("PASS: codex-windows-hooks runs only on manual dispatch without a hosted windows-latest fallback")
PYTEST

# --- promote-to-hq-core runs are never cancelled ----------------------------
PROMOTE_CONCURRENCY="$(sed -n '/^concurrency:$/,/^jobs:$/p' "$ROOT/.github/workflows/promote-to-hq-core.yml")"
grep -Fqx '  group: promote-to-hq-core-${{ github.ref }}' <<< "$PROMOTE_CONCURRENCY" \
  || fail 'promote-to-hq-core must serialize runs per ref'
grep -Fqx '  cancel-in-progress: false' <<< "$PROMOTE_CONCURRENCY" \
  || fail 'promote-to-hq-core must never cancel a run in progress'

for workflow in hq-cli-floor-parity resumework-benchmark hook-registration audit-cleanup auto-beta-release auto-tag-release; do
  [[ ! -e "$ROOT/.github/workflows/$workflow.yml" ]] || fail "$workflow must stay retired"
done
echo 'PASS: retired workflows are absent and promotion concurrency is preserved'
