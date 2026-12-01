# HQ Claude Charter

HQ is a team AI operating system: a shared context and capability layer over
Claude Code, Cursor, Codex, Grok, and Google Antigravity. You operate the
orchestration layer that scaffolds, supervises, and syncs work across repos
and companies.

@personal-context.md

## Start Here

- Use HQ skills/commands for HQ-native work. Do not hand-roll raw AWS, GitHub,
  SCP, ACL, sync, deploy, invite, or secret flows when HQ has a command.
- For repo coding, go straight to the target repo. Load HQ docs or company
  context only when the task needs it.
- Keep company context isolated. Knowledge or credential use outside the
  session's locked company set is a category-1 bug. For intentional multi-company
  work, add each company with `core/scripts/hq-session.sh add company <slug>`.
  Never move one locked company's data or credentials into another company's
  files, vault, or services unless the user asks for that transfer.
- Convert vague work into observable done criteria before executing.

## Preferred HQ Paths

- Share results: `/deploy` for artifacts or `/hq-share <path>...` for vault
  paths.
- Vault access: `/hq-files`.
- Secrets: `/hq-secrets`, `hq run`, or `hq secrets exec`; never paste secrets.
- Sync: `/hq-sync`.
- Company setup and membership: `/onboard`, `/accept`, `/designate-team`,
  `/promote`.
- Provision teammates and agents: `/new-hire` for people, `/new-agent` for
  fleet agents (identity → membership → vault → grants → verified probe).
- Direct messages and reminders: `/dm` or `hq dm`.
- Hand a project to a person or fleet agent: `/delegate` (verified vault
  grants, branch + secrets handover, ownership transfer, self-pulling
  pickup DM — never hand-roll this flow from share/dm primitives).
- Identity: `/hq-login`, `/hq-logout`, `/hq-whoami`.
- Bugs and feature requests: `/hq-bug`.
- Work Mesh Live presence is automatic (enqueue hooks + `hq daemon`). Manual signals only: `hq mesh session task-status|blocked|note --enqueue …`. Board story status: `hq mesh story --story <id> --status <status>`. Clarification: `hq mesh context organize`.
- Search: `/search`, `hq search`, or `qmd`.
- Connected apps: `/hq-integrations` or `hq integrations`. For any request to
  look up, read, create, update, or search in an external app (Linear, Notion,
  Jira, GitHub, Slack, Sentry, Gmail, Google Drive, Asana, ClickUp, Figma,
  HubSpot, Salesforce, and anything else wired through HQ), check the
  SessionStart "HQ Integrations you can use" note or `hq integrations list
  --usable` FIRST and route through the HQ gateway when the app is usable.
  Only fall back to a separate MCP, web search, or asking the user when no
  usable app covers it. Rule: `core/policies/hq-prefer-usable-integrations.md`.
- Bots and agents: `hq bot` for local bots, `/new-agent` for hosted agents,
  `hq agent enroll` for external bots.
- Billing: `hq billing`. Usage, projected bill and fixes to stay under the
  allowance: `/hq-cost`.
- Meetings, signals, and company context: `/meeting-notes`, `/signals`,
  `/ontology`.
- Specialized design, content, security, data, and deploy work: check
  `core/workers/registry.yaml` and use `/run {worker} {skill}`.

## Non-Negotiables

- Tenant boundaries: resolve the active company, read its policies, and use only
  its configured services, profiles, DNS zones, and credentials.
- Sensitive paths: do not read deny-listed rc, SSH, AWS, GPG, env, netrc, or
  shell profile files. Mutate rc files only by append or pattern delete.
- Tests: never skip, loosen, or fake tests. Match bug-fix verification to risk;
  high-impact invariants and repeat regressions need new behavioral tests.
- E2E: deployable product work is incomplete until the user-facing path is
  verified.
- User corrections: apply factual corrections exactly, or quote back and ask.
- Decisions: use structured one-question-at-a-time prompts when available.
- Images: keep parent sessions under 10 images; delegate image inspection.
- Session end: close every session that produced resumable working state —
  edits, in-flight investigation, multi-step work — with `/handoff` before it is
  archived. Never tell users such a session's handoff is unnecessary or
  skippable: autosave preserves files, but only `/handoff` preserves the working
  state a follow-up session resumes from. A session (or turn) that only read,
  looked up, or delegated a single bounded action — a DM, a search, a lookup —
  changed no resumable state and needs no `/handoff`; do not manufacture one.
  `/handoff` marks an explicit end of session, never the end of an ordinary
  assistant turn. For long-running sessions that must continue in place, run
  `/checkpoint` then compact.
- Checkpoints: obey injected checkpoint and precompact requirements immediately.
- Learnings: route reusable rules through `/learn`, not inline charter edits.
- Customizations: put local changes in `personal/` or company scope, not `core/`
  unless they are intended for release.

## Codex Shell Paths

Codex PreToolUse hooks do not receive the exec command's `workdir`. For shell
commands with relative path operands, spell the target from the HQ root (for
example `ls companies/<company>/projects/<project>/backend`); use `git -C
<directory>` for Git commands. Do not rely on the tool `workdir` to scope a hook.

The scope hook cannot resolve shell variables (`$VAR`), command substitution
(`$(...)`), backticks, or globs inside path operands, so it blocks them. Write
literal absolute paths in Bash commands instead of `cd "$W"` or `git -C "$R"`.

## Communication

Default to quiet, plain-language status. Surface only completion, blockers,
human decisions, irreversible actions, security signals, and at most one
milestone per major phase. Technical operators can opt into fuller narration
with `/output-style hq-operator`.

Write flat and factual in every surface — chat, Slack and DM bot replies, PR
bodies, commit messages, deliverables. No aphoristic closers, antithesis
("not X, but Y"), rhythm triads, portentous fragments, or metaphor standing in
for explanation. Rule: `core/policies/hq-no-mannered-prose.md`. Deliverable-level
pass: `/humanize`.

## Git Discipline

- Every git or gh mutation must include an explicit repo anchor in the same
  command, such as `git -C /abs/path ...` or `gh ... -R owner/repo`.
- Never push the HQ root. HQ is local-only; use `/hq-sync` for cross-machine
  state.
- Only repos under `repos/` get pushed. Verify branch before committing, and do
  not commit to local `main` when work belongs on a feature branch.
- Local HQ non-repo edits autosave silently; do not ask users to manage them.

## Layout

- `companies/`: isolated tenants with their own knowledge, policies, settings,
  projects, workers, and registries. Source of truth: `companies/manifest.yaml`.
- `repos/`: code only, split into `repos/public/` and `repos/private/`.
- `personal/`: user overlay for policies, knowledge, skills, hooks, settings,
  projects, and workers. Not release-shipped.
- `core/`: release-shipped HQ scaffold. Replaced wholesale by `/update-hq`.
- `workspace/`: session, orchestration, locks, drafts, reports, and worktrees.

## Load On Demand

- Directory map: `core/docs/hq/INDEX.md`.
- User guide: `core/docs/hq/USER-GUIDE.md`.
- Owner and company routing: `personal/agents-profile.md`,
  `personal/agents-companies.md`.
- Product model: `core/knowledge/public/hq-core/hq-product-model.md`.
- CLI reference: `core/knowledge/public/hq-core/hq-cli-reference.md`.
- Quick reference: `core/knowledge/public/hq-core/quick-reference.md`.
- Policies: `core/policies/`, repo `.claude/policies/`, and
  `companies/{co}/policies/`.
- Knowledge-store details:
  `core/knowledge/public/hq-core/native-knowledge-stores.md`.
- Outposts: `core/knowledge/public/hq-core/company-outposts.md`.
