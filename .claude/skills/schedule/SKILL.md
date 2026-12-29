---
name: schedule
description: "Schedule recurring Claude/Codex agent jobs on a personal or company Outpost — structured checklist requirements, dm alert profile, status-aware list from hq-pro. Alias: /job (deprecated)."
allowed-tools: Read, Write, Edit, Grep, Glob, Bash, Bash(hq core jobs schedule-parse:*), Bash(hq core jobs validate:*), Bash(hq:*), AskUserQuestion
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. Requires hq CLI. On Antigravity 2.34+, /schedule collides with the built-in slash command."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
  hq_collisions: "antigravity:schedule"
---

# /schedule — Outpost recurring agent jobs

Define a job here; hq-sync carries the registry to the personal or company Outpost that runs it; systemd
timers (reconciler) and headless Claude/Codex run there. **Never** install
cron/launchd/systemd on the calling laptop.

**Alias:** `/job` → load this skill (deprecated name). Tell the user once to
prefer `/schedule`.

Schema: `core/knowledge/public/hq-core/outpost-jobs-spec.md`  
Validate before every write: `hq core jobs validate <file>`  
NL → cron: `hq core jobs schedule-parse [--tz IANA] "<text>"`

## Commands

| Invoke | Action |
|--------|--------|
| `/schedule add "…"` | Checklist + NL schedule → validated YAML |
| `/schedule list` | Registry YAML ∪ hq-pro status |
| `/schedule rm <id>` | Delete the job file and check it is gone from the vault |
| `/schedule enable\|disable <id>` | Flip `enabled` + validate + sync |
| `/schedule run-now <id>` | Remote one-shot on Outpost (when runner exists) |
| `/schedule probe [id]` | Trigger / show Outpost requirements probe status |

Args arrive in `$ARGUMENTS`.

## Hard rules (non-negotiable)

1. **No local readiness gate.** Never treat laptop `claude`/`codex` login or
   local `hq secrets list` visibility as proof the job can run. Readiness comes
   only from the **hq-pro jobs status API** (or `pending_probe` until a row
   exists). Local secret listing is for **picking names** into the checklist.
2. **No local timers.** Do not write crontab, launchd plists, or systemd units
   on the calling machine.
3. **Validate before write.** Always run `hq core jobs validate` on the target file;
   abort the write if it fails.
4. **No Outpost → no file.** Check the Outpost that will run the job: for a
   company job, `hq outposts list --company <co>`; for a personal job,
   `hq outposts list --json`. If there is none (or auth fails), explain in
   plain language and offer to create the matching kind: a company Outpost
   for a company job, a personal Outpost for a personal job. Quote first for
   either kind: run `hq outposts provision --company <co>` (company) or
   `hq outposts provision --personal` (personal) without `--yes`, which
   prints the price and creates nothing. Show the price, and create it with
   the same command plus `--yes` only after the user says yes.
   **Do not write** a job YAML. A personal job never falls back to a company
   Outpost.
5. **Structured checklist is primary.** Requirements come from AskUserQuestion
   (or equivalent one-question prompts), not free-form LLM inference. An
   optional "suggest from prompt" assist may pre-fill options but **never**
   writes without checklist confirmation.
6. **Cron only in YAML.** NL schedules are resolved at add time and never
   stored raw (`hq core jobs schedule-parse`).
7. **After every mutation** (add/rm/enable/disable): HQ uploads the change by
   itself. Check that the vault has it, because the box reads it from there:
   ```bash
   hq files cat personal/jobs/<id>.yaml --personal
   ```
   For a company job, use `hq files cat companies/<co>/jobs/<id>.yaml --company <co>`.
   If the change is not there after a few minutes, run `/hq-sync` and check once
   more. Still not there: stop and tell the user the box does not have it yet.
8. **Company Outposts register jobs through the CLI.** A job on a company
   Outpost runs only after `hq outposts jobs register --company <co>
   [--outpost <name|id>] --prompt … --cron … --timezone …` accepts it. A YAML
   file alone schedules nothing. Confirm the job id and next run in
   `hq outposts status --company <co>`. See
   `core/knowledge/public/hq-core/company-outposts.md`.
9. **Company Outposts run scheduled jobs only.** This skill is the place a
   company Outpost is offered. Do not suggest a company Outpost for sessions,
   lanes or Remote Control work; that placement follows
   `core/policies/hq-lane-outpost-choice.md`.

## Resolve HQ root + scripts

1. Prefer cwd / `$CLAUDE_PROJECT_DIR` when it contains `core/core.yaml`.
2. Else resolve HQ root (`~/.hq/menubar.json` → `hqPath`, else walk for
   `core/core.yaml`).
3. Scripts must exist:
   - `hq core jobs validate` / `hq core jobs schedule-parse`
   If missing, say the feature branch is not installed in this tree and stop.

## Status API (US-009)

| | |
|--|--|
| **List** | `GET {base}/outpost/jobs/status` |
| **One job** | `GET {base}/outpost/jobs/status/{jobId}` |
| **Base URL** | `$HQ_VAULT_API_URL` or `https://hqapi.hq.computer` (same plane as `hq outposts`) |
| **Auth** | `Authorization: Bearer <Cognito accessToken>` from `~/.hq/cognito-tokens.json` (refresh via `hq auth refresh` / `hq core deploy-identity-resolve` if expired) |
| **Cache** | ≤ **30s**; prefer a fresh GET after add/rm/enable/disable/probe |
| **Public fields** | `job_id`, `readiness` (`pending_probe`\|`ready`\|`blocked`\|`unknown`), `last_probe_at`, `last_run_at`, `last_exit`, `failure_class`, `next_actions[]`, `updated_at`, `cache_guidance_seconds` |

On **any** status API failure (network, 404 not-deployed, 5xx, auth): still list
every registry YAML job and mark status **`stale/unknown`** — never silently
omit jobs. New jobs with no status row show readiness **`pending_probe`**.

```bash
BASE="${HQ_VAULT_API_URL:-https://hqapi.hq.computer}"
TOKEN="$(jq -r '.accessToken // empty' ~/.hq/cognito-tokens.json)"
curl -fsS -H "Authorization: Bearer $TOKEN" "$BASE/outpost/jobs/status"
# → {"statuses":[{job_id,readiness,...}, ...]}  or error → treat as stale
```

Ingest (`POST /outpost/internal/jobs-status`) is **Outpost-only** (instance
token) — the laptop skill never calls it.

## Alert profile (first mutating command)

Path: `personal/settings/schedule-alerts.yaml`

On the **first** `/schedule` mutation in this tree (add / enable / disable / rm
when profile missing):

1. Ask once (AskUserQuestion): remediation channel — default **dm**. Options:
   `dm` | `slack` | `email` | `outpost-session`.
2. Write:

```yaml
channel: dm
destination: {}
updated_at: "2026-08-23T18:00:00Z"   # now UTC ISO-8601
```

3. If the user picks `slack` / `email` / `outpost-session`: **still save** that
   channel + any destination fields they provide, but **warn** that v1 delivery
   only implements **dm** and runtime falls back to dm (`channel_unimplemented`).
4. Later mutations skip the prompt if the file exists.
5. **execution_surface** (optional, same first-mutate prompt or follow-up):
   `headless` (default, fire-and-forget) | `remote` (Claude Desktop remotes —
   named `schedule/<job-id>`, prompt auto-started; finished runs move to
   **Archived**). Write into the profile as `execution_surface: remote|headless`.
   Per-job override: `exec.surface`.

## `/schedule add`

### 0. Preconditions

- Auth: `hq whoami` works (else `/hq-login`).
- Outpost: `hq outposts list --company <co>` (company job) or
  `hq outposts list --json` (personal job) has ≥1 row. Else CTA + stop (no file).
- Owner email: from `hq whoami`.

### 1. Parse schedule from `$ARGUMENTS`

Strip a leading `add` token. Remainder is NL or cron (and optional job blurb).

Split loosely: schedule phrase vs job description when both appear
(e.g. `every weekday at 9am, triage new Sentry issues`).

```bash
hq core jobs schedule-parse --tz "$TZ_IANA" "$SCHEDULE_TEXT"
# → {"ok":true,"cron":"...","timezone":"...","human":"...","source":"nl"|"cron"}
```

Resolve `$TZ_IANA` as the user's local zone when not overridden (the parse
script detects host IANA by default). **Confirm** `human` with the user before
write ("I'll schedule this for: … — look right?").

### 2. Requirements checklist (AskUserQuestion — required)

Walk **one question at a time**:

1. **Runtime** — `claude` | `codex` (required).
2. **Secrets** — multi-select from `hq secrets list` / `hq secrets --personal list`
   (and company list when scoped). Store **names only**. Empty list allowed.
3. **Company** — optional slug (`companies/{co}` must exist for company jobs).
4. **cwd** — optional HQ-root-relative path.
5. **tools[]** — optional hints (e.g. `hq-secrets`, `hq-dm`).
6. **Scope** — `personal` (default) → `personal/jobs/{id}.yaml` vs
   `companies/{co}/jobs/{id}.yaml`.
7. **notify** — `profile` (default, uses schedule-alerts) | `dm` | `none`.
8. **timeout_seconds** — default `600` (US-001); clamp 60..14400.
9. **name** / **id** — human label; id = kebab-case slug unique across
   `personal/jobs` + `companies/*/jobs`.

Optional assist: suggest secrets/cwd/runtime from the prompt text, then present
them as checklist defaults — user must confirm.

**Do not** run local CLI auth checks as a gate. You may mention that the
Outpost will probe later.

### 3. Alert profile

If `personal/settings/schedule-alerts.yaml` missing → prompt + write (see above).

### 4. Write YAML

Do **not** include a readiness field. Example shape:

```yaml
id: daily-sentry-triage
name: Daily Sentry triage
schedule: "0 9 * * 1-5"
timezone: America/Los_Angeles
runtime: claude
exec:
  prompt: "Triage new Sentry issues and DM a summary."
cwd: companies/indigo/projects/foo   # omit if unset
timeout_seconds: 600
notify: profile
enabled: true
owner: user@example.com
created_at: "2026-08-24T00:00:00Z"
requirements:
  runtime: claude
  secrets:
    - SENTRY_API_TOKEN
  company: indigo          # omit if unset
  cwd: companies/indigo/projects/foo
  tools:
    - hq-secrets
```

`exec` is either `prompt:` or `skill:` (+ optional `args`), never both.

### 5. Validate → check the vault

```bash
hq core jobs validate personal/jobs/{id}.yaml   # or company path
# on success, HQ uploads it by itself; check that it arrived (hard rule 7):
hq files cat personal/jobs/{id}.yaml --personal
```

### 6. Report

- Echo confirmed local schedule (`human`).
- Say list readiness will show **`pending_probe`** until the Outpost probe
  ingests status (US-008) — not a local green check.
- Remind: box picks up registry via sync + reconciler; timers arm only when
  status.readiness=`ready`.

## `/schedule list`

1. Collect jobs: `personal/jobs/*.yaml` and `companies/*/jobs/*.yaml` (yq/id).
2. Fetch status API (above). Build a map `job_id → status`.
3. Print a table: id, name, schedule/tz, enabled, runtime, **readiness**,
   last_probe, last_run, failure_class, next_actions (short).
4. Merge rules:
   - status hit → use API readiness fields
   - no row → `pending_probe`
   - API down/error → show YAML fields + readiness `stale/unknown` (label clearly)

Never hide a registry job because status failed.

## `/schedule rm|enable|disable`

- Resolve file by `id` (scan registry dirs).
- rm: delete file. enable/disable: set `enabled` true/false via yq, re-validate.
- Ensure alert profile exists on first mutation.
- Check the vault has the change (hard rule 7).
- rm: a file deleted here can stay in the vault. If `hq files cat` still shows
  it, preview with `hq files delete companies/<co>/jobs/<id>.yaml --company <co>
  --dry-run` (personal job: `personal/jobs/<id>.yaml --personal`). The preview
  must list that one file and nothing else. Show it and ask. Only after a yes,
  run it again with `--yes` in place of `--dry-run`, then check with `hq files
  cat` that it is gone. No yes, or nobody to ask: leave it and say the job is
  still in the vault.
- enable does **not** claim the job is ready — readiness stays API-driven.

## `/schedule probe [id]`

- Prefer remote: run `hq core job probe` on the Outpost via
  `hq outposts exec -- …`. Do not invent a local "ready".
- If the Outpost's hq has no `hq core job probe`: show the job's requirements
  checklist and next actions (share secrets / device login on Outpost) without
  marking ready.
- After a successful remote probe, refresh status GET for display.

## `/schedule run-now <id>`

- `hq outposts exec` a one-shot `hq core job run --job-id <id>` on the box
  (the native runner the scheduled units start).
- If the box's hq has no `hq core job run`: say the runner is not installed
  yet; do not fake a local run.

## Deprecated `/job`

If invoked as `/job`, say the command is now `/schedule`, then continue with
this skill.

## See also

- Spec: `core/knowledge/public/hq-core/outpost-jobs-spec.md`
- PRD: `companies/indigo/projects/outpost-scheduled-jobs/prd.json` (US-003)
- Validator: `hq core jobs validate`
- Parser: `hq core jobs schedule-parse`
- Status: hq-pro `GET /outpost/jobs/status` (US-009)
- Probe: `hq core job probe` (US-008 — peer)
- Runner: `hq core job run` (scheduled units start it)
