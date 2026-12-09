---
name: update-hq
description: Upgrade HQ from the latest hq-core release.
allowed-tools: Read, Bash, Bash(HQ_ROOT={hq-root} hq core migrate-policy-triggers:*), Bash(node core/scripts/migrate-retired-core-callers.mjs:*), Bash(bash core/scripts/check-hq-hooks.sh:*), Bash(hq core restore-hook-settings:*), Bash(hq core remove-stray-gate-hooks:*), Bash(bash core/scripts/remove-retired-core-hooks.sh:*), Bash(bash core/scripts/remove-installed-test-files.sh:*), Bash(bash core/scripts/prune-orphan-core-policies.sh:*), Bash(hq core update-hq-install-offer:*), Bash(hq core normalize-eol-lf:*), Bash(bash core/scripts/lib/hq-core-source.sh:*), Bash(bash core/scripts/hq-cli-floor-check.sh:*), Bash(hq reindex:*), Bash(hq-hook antigravity-catalog:*), AskUserQuestion
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. Requires hq CLI."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
---

# /update-hq — HQ Upgrade

Upgrade your HQ installation from the latest `indigoai-us/hq-core` release by delegating to **`hq rescue`**, the canonical drift-preserving updater. `hq rescue` re-syncs your HQ core to the target release using a three-way merge that preserves your local edits, takes a pre-op safety snapshot, and reports what changed.

**User's input:** $ARGUMENTS

## Why `hq rescue`

`/update-hq` used to hand-roll the upgrade: fetch `MIGRATION.md`, parse migration sections, then three-way-merge each file one at a time over `gh api`. `hq rescue` does all of that natively and more reliably — it classifies every core path (clean / drifted / locally-added), three-way merges drift against the release, force-takes infrastructure files that must not carry conflict markers, snapshots to `~/.hq/backups` first, and prints a single summary. This skill now just maps your arguments onto `hq rescue` flags, previews the plan, and surfaces the result.

## Argument parsing

Map `$ARGUMENTS` onto `hq rescue` flags:

| User input | `hq rescue` flag | Meaning |
|---|---|---|
| `--check` / `--dry-run` | `--check` | Plan only — classify and report, change nothing on disk |
| `v{X.Y.Z}` (bare version) | `--ref v{X.Y.Z}` | Upgrade to a specific release instead of latest |
| `--ref <ref>` | `--ref <ref>` | Target tag/branch (default: latest hq-core release) |
| `--staging` | `--staging` | Use the staging release channel |
| `--source <repo>` | `--source <repo>` | Override the source repo |
| `--paths <list>` | `--paths <list>` | Narrow the rescue to comma-separated top-level paths |
| `--floor-sha <sha>` | `--floor-sha <sha>` | Pin the three-way history floor to a 40-char commit SHA |
| `--no-backup` | `--no-backup` | Skip the pre-op snapshot (default: keep it) |
| `-y` / `--yes` | `-y` | Skip the confirmation prompt |
| `--hq-root <path>` | `--hq-root <path>` | Operate on a specific HQ root (defaults to auto-detected) |

The legacy `--from v{X.Y.Z}` flag is gone — `hq rescue` detects the three-way history floor automatically. Pin it manually with `--floor-sha` only if the user explicitly asks.

## Phase 1: Preflight

Verify the `hq` CLI is available:
```bash
command -v hq
```
If it is missing, hard stop and tell the user to install the HQ CLI (e.g. `npm i -g @indigoai-us/hq-cli`, or per their install method) before re-running `/update-hq`.

## Phase 2: Plan (always dry-run first)

Always preview before applying. Run rescue in check mode with the user's mapped flags:
```bash
hq rescue --check {mapped-flags}
```
Surface the plan in plain terms: the target release, how many paths are clean vs. carry local drift vs. are locally added, and anything rescue flags for manual review.

If the user passed `--check` / `--dry-run`, **stop here** — report the plan and write nothing.

Before an applying run, check the incoming release's `core/core.yaml` from the
exact source repository and ref shown by the plan. The source address comes
from `HQ_CORE_SOURCE` (env var, else `~/.hq/core-source.json`), which defaults
to `indigoai-us/hq-core` on GitHub, with `indigoai-us/hq-core-staging` as the
staging repo. `--staging` selects the staging repo, and `--source` or `--ref`
overrides those defaults. Read only the metadata file through the shared
resolver, passing `--staging` or `--source <owner>/<repo>` when the user did:

```bash
bash core/scripts/lib/hq-core-source.sh core-yaml --ref <target-ref> [--staging | --source <owner>/<repo>]
```

The resolver uses `gh api` when the source is GitHub and a plain request with
no GitHub credentials for any other host.

If `bash core/scripts/lib/hq-core-source.sh print` shows a source other than
the defaults, compare it with the source named in the `hq rescue --check` plan.
An `hq` CLI without `HQ_CORE_SOURCE` support plans from the GitHub default. If
the plan's source differs from the configured one, stop, tell the user to update
the `hq` CLI, and do not apply.

If the metadata file cannot be read from the planned source and ref, stop and
report that failure; do not apply the release.

If the file declares `requiresHqCli`, compare the installed CLI with that floor
using `core/scripts/hq-cli-floor-check.sh`. If the floor is malformed, stop and
report its value. The reader accepts an HQ root, so place the fetched file under
a temporary `core/core.yaml` and run
`bash core/scripts/hq-cli-floor-check.sh --required <that root>` as its own
command (exit 1: no floor declared; exit 2: the key is duplicated). If
the CLI is older, include the required CLI upgrade in the plan. Do not install
it before the user confirms the applying run.

## Phase 3: Confirm and apply

If this is not a dry run, confirm with `AskUserQuestion` (skip the prompt only if the user already passed `-y` / `--yes`):

1. Apply this upgrade (recommended)
2. Cancel

If the incoming release requires a newer CLI, run the upgrade after this
confirmation and before rescue:

```bash
npm install -g @indigoai-us/hq-cli@latest
```

Then check the installed version again by running
`bash core/scripts/hq-cli-floor-check.sh update-hq '<requiresHqCli value>'`
as its own command (do not `source` the library into the session shell;
the credential guard refuses that). If the
install fails or the CLI still misses the floor, stop without applying the
scaffold release and show the upgrade command. Do not run rescue until the floor
check passes.

Only after that check passes, run rescue with `-y` so it does not prompt again:
```bash
hq rescue -y {mapped-flags}
```

Keep the pre-op backup: do **not** pass `--no-backup` unless the user explicitly asked for it. `hq rescue` writes a snapshot under `~/.hq/backups` before touching anything, which is the recovery path if a merge goes wrong.

## Phase 4: Verify project hooks, repair if needed, and report

After a successful rescue, backfill policy triggers once from the updated HQ root
(the selected `--hq-root`, if supplied):

```bash
HQ_ROOT={hq-root} hq core migrate-policy-triggers
```

Run this for stable and staging updates before the hook health check. If it fails,
report the failure and stop; do not claim the update completed. This idempotent
migration also runs at SessionStart through the hash-gated native
`migrate-policy-triggers` hook, which covers policies that arrive by
`/hq-sync`, a CLI update or a hand edit.

`hq rescue` preserves user drift and replaces release-owned paths. Its settings
reconcile can empty `.claude/settings.json` hook arrays and relocate hook entries
into `.claude/settings.local.json`.

Before `remove-retired-core-hooks.sh` deletes retired `core/scripts/*.sh`
forwarders and twins, preview whether any local shell scripts under `personal/`
or `companies/*/` still call those retired scripts by path:

```bash
node core/scripts/migrate-retired-core-callers.mjs --check --root {hq-root}
```

It scans only shell files (`.sh`, `.bash`, and extensionless files with a
`sh`/`bash` shebang) under `personal/` and `companies/*/`, skipping `.js`/`.mjs`/`.ts`,
markdown, docs, knowledge notes, threads, history, symlinks, and non-UTF-8 files.
It prints each safe rewrite (`would rewrite <path>:<line>: ...`) and each
reference it cannot rewrite safely (`needs manual change <path>:<line>: ...`),
exiting 1 when either is found and 0 when clean.

If `--check` prints any `would rewrite` lines, show the user the full planned
change list (and any `needs manual change` lines) and ask with `AskUserQuestion`
whether to apply those rewrites (for example: "Apply these rewrites (backs up
each changed file first)" vs. "Skip — I will update them manually"). Run
`--apply` only on yes:

```bash
node core/scripts/migrate-retired-core-callers.mjs --apply --root {hq-root}
```

`--apply` writes a backup copy of each changed file under
`~/.hq/backups/update-hq-retired-core-callers-<time>/` (under its path in the
HQ root) before updating the file atomically, and prints `backup: <path>` along
with every `rewrote <path>` and `needs manual change <path>:<line>` line. Show
the user the updated files, the backup folder, and any `needs manual change`
lines so they can update unsupported forms (quoted paths, runner flags,
absolute/`$HOME` paths, `${HQ_ROOT:-...}`, `source`/`.`, or combined existence
checks) by hand. If `--check` printed only `needs manual change` lines and no
`would rewrite` lines, skip `--apply` and show the user those `file:line`
references.

Then restore shipped hook wiring before checking health — a second rescue
repeats the same relocate:

```bash
hq core restore-hook-settings {hq-root}
hq core remove-stray-gate-hooks {hq-root}
bash core/scripts/remove-retired-core-hooks.sh {hq-root}
bash core/scripts/check-hq-hooks.sh --root {hq-root}
```

After `hq rescue` restores the shipped hook settings, run the cleanup before the
health check. This order applies to stable updates and `--staging` replacements.
The cleanup removes local hook commands that point to registry scripts. It keeps
the local `env` and `permissions` sections and unrelated hooks.

`hq rescue` keeps files that the new release no longer ships. The retired-hook
cleanup deletes core hook files a release retired, such as the old Stop leaf
`70-work-mesh-done.sh`, when they still match a released copy. It keeps a file
with local edits and names it in its output; master-hook does not run that
Stop leaf either way. It also keeps a file whose folder is a symlink out of
`core/hooks`. Show the user every `kept` or `could not remove` line it prints,
with the file path, so they can delete or keep that file themselves. A failed
removal makes it exit 1; report that line and continue with the health check.

An update also removes the release's test files from the install. `hq rescue`
no longer copies test folders (the `tests` folders of the core scripts, the
hooks, skills and workers), fixture and hook-corpus folders, or test files
such as `*.test.sh` into an install; the release repository keeps them
for its own checks. On an existing install it deletes a test file the previous
release installed when the file is byte-identical to that released copy. It
keeps a test file you changed, and one whose folder links outside the HQ root,
and prints a `kept (release test file ...)` line for each. Show the user those
lines with the file path. When rescue reports `Baseline: HEAD compare`, it has
no previous release to compare with and removes no test file on that run. Eight
test files that shipped scripts run, the hook test cases that
`hq doctor --deep` reads, and worker skill documents named `*-test.md` stay
installed. This needs an `hq` whose rescue has the install exclusion list; an
older `hq` still copies the test files.

Then take out the test and tooling files the release no longer ships, which
rescue on an older `hq` copies in or leaves behind (the `Baseline: HEAD compare`
case, the CI and release scripts). Preview first:

```bash
bash core/scripts/remove-installed-test-files.sh {hq-root} --check
```

It lists each file it would move (`would move: <path>`) and exits 1 when there
is one, 0 when there is none. It scans only the release-owned trees (`core/`,
`.claude/`, `.codex/`, `.grok/`, `.agents/`). It uses the same rules the release runs on its
tarball (hq-cli's `scripts/check-function-manifest.mjs --installed-core`, `hq`
5.345.221 or newer, with the rules in `core/scripts/release-install-excludes.rsync`).
It never touches any other top-level folder or file (git, company, repo,
personal, workspace, `.hq` state, the user's own folders), installed packs
other than `core/packages/hq-pack-cowork/`, company or pack skills
(`.claude/skills/<prefix>:<name>/`) and their wrappers, `node_modules` folders,
the test files that shipped scripts run, or a file behind a linked folder
(printed as `kept`).

Show the user the count and the listed paths, and ask with AskUserQuestion
whether to move them. Run it only on yes:

```bash
bash core/scripts/remove-installed-test-files.sh {hq-root}
```

It moves each file into `~/.hq/backups/update-hq-test-files-<time>/` under its
path in the HQ root (nothing is deleted, so a file the user changed can be
copied back), removes folders the moves left empty, and runs the check again.
Report the `moved N` line and the backup folder. Exit 0 means the installed-core
check is clean. Exit 1 means a move failed or a file is still reported: show
those lines and continue. Exit 2 (no `node`, or an `hq` older than 5.345.221)
means nothing was moved: say so and continue with the health check.

Then check for orphaned `core/policies/*.md` files that previous releases
shipped and later retired or removed (since `hq rescue` keeps files the new
release no longer ships, stranded `SessionStart` policies can otherwise fill
the startup policy budget and truncate session context). Preview first:

```bash
bash core/scripts/prune-orphan-core-policies.sh {hq-root} --check
```

It compares regular top-level `*.md` files in `core/policies/` against the
shipped manifest (`core/settings/shipped-core-policies.txt`), skipping symlinks
(such as `personal/policies/` overlays) and `_digest.md`. It prints
`would move: core/policies/<name>` for each orphan and exits 1 when any are
found, 0 when clean.

If `--check` finds orphans, show the count and sample paths, and ask with
`AskUserQuestion` whether to move them to backup. Run apply only on yes:

```bash
bash core/scripts/prune-orphan-core-policies.sh {hq-root}
```

It moves each orphan into `~/.hq/backups/update-hq-orphan-policies-<time>/core/policies/`
(nothing is deleted) and reports `moved N orphan policy file(s) to <backup>, K symlink(s) kept`.

If settings.json is missing or still invalid, repair the released `.claude` tree,
restore hooks again, and re-check. Keep any other mapped release flags such as
`--ref` / `--staging`; omit a user-provided `--paths` restriction because this
repair must include `.claude`:

```bash
hq rescue -y --paths .claude {mapped release flags}
hq core restore-hook-settings {hq-root}
hq core remove-stray-gate-hooks {hq-root}
bash core/scripts/remove-retired-core-hooks.sh {hq-root}
bash core/scripts/check-hq-hooks.sh --root {hq-root}
```

If the second check fails, stop and report its exact diagnostics; do not claim
the update completed successfully. See `core/docs/hq/HOOKS-NOT-FIRING.md` for
the Desktop/SDK cwd and `settingSources` recovery instructions.

After a real terminal CLI session, the user can additionally prove the
policy-trigger hook actually ran:

```bash
bash core/scripts/check-hq-hooks.sh --root {hq-root} --require-ledger
```

The affected Claude Code app/SDK runtime does not dispatch command-hook events,
even with valid project settings. `settingSources: ["project"]` can load native
project context but cannot make that runtime enforce shell hooks. The durable
`.claude/personal-context.md` import remains available there; use host-side
enforcement or terminal Claude Code for work that requires a mechanical block.

Then relay rescue's summary in plain language: what was updated, what kept
local edits, hook-health status, and anything that needs manual follow-up.
Refresh the search index and the capability-filtered Antigravity skill catalog
so new/renamed content is findable and `.agents/skills/` stays within budget
(`hq reindex` runs native Rust `hq-hook antigravity-catalog` automatically):

```bash
hq reindex
# Or directly: hq-hook antigravity-catalog --root {hq-root}
qmd update 2>/dev/null || true
```

After the hook health check passes, check whether the one-time global HQ
runtime offer is available:

```bash
hq core update-hq-install-offer --check
```

The helper prints `offer`, `answered`, `installed`, or `off`. It uses the
installed hq CLI's existing `hq-anywhere-runtime` flag reader and the active
session's bound company. Missing or outdated CLI support, an unresolved
company UID, an unavailable flag service, or a flag value other than true all
count as `off`. The current reader does not evaluate person-only overrides
when no company is bound.

If the result is `offer` and this session can ask the user interactively, use
one `AskUserQuestion` with the question “Install the HQ runtime globally now?”
and these choices:

1. Install the HQ runtime globally now
2. No thanks

Record the answer before taking any follow-up action:

```bash
hq core update-hq-install-offer --accept
# or
hq core update-hq-install-offer --decline
```

Run `hq install --global` only when `--accept` prints `accepted`. A decline is
recorded and the offer does not repeat. If the helper reports `answered` or
`installed`, take no action. If the session is headless, non-interactive, or
cannot use `AskUserQuestion`, run `--decline`; do not install. The answer is
stored at `~/.hq/anywhere/update-hq-install-offer.json`, next to the global
install records, so it survives HQ core updates. If installation fails after
acceptance, report the failure and give the user `hq install --global` as a
manual retry command; do not ask again.

Setup steps for users live in one page:
`core/knowledge/public/hq-core/hq-anywhere-runtime.md`. Point users there
instead of restating them.

## Phase 5: Normalize line endings (post-rescue)

After a successful apply (skip on `--check` / dry-run), rewrite the worktree so tracked text is LF on disk. Existing Windows installs that already materialized CRLF do not pick up `eol=lf` from `.gitattributes` on pull alone — `git status` stays clean while on-disk bytes stay CRLF.

Normalize tracked LF line endings under the HQ root:

```bash
hq core normalize-eol-lf {hq-root}
```

- **Exit 0** — report "line endings normalized (or already LF)".
- **Exit 2** (dirty tree) — do not fail the upgrade; tell the user the upgrade applied but EOL rewrite was skipped because the tree is dirty, and they can re-run the script after commit/stash.
- **Missing script** — skip silently (older releases).
- Safe on macOS/Linux (no-op when already LF).

## Rules

- **Delegate to `hq rescue`** — never hand-roll the migration. No `gh api` fetch/parse/merge loop, no `MIGRATION.md` parsing. `hq rescue` is the single source of truth for upgrades.
- **Always dry-run first** — run `hq rescue --check` and show the plan before applying, unless the user passed `-y` / `--yes`.
- **Preserve drift** — `hq rescue` three-way merges local edits by default. Never pass `--no-backup` and never force an overwrite unless the user explicitly asks.
- **`hq` CLI required** — hard stop if `hq` is not installed.
- **Staging is opt-in** — only pass `--staging` when the user asks for the staging release; default is the latest stable hq-core release.
- **Idempotent** — rescue compares against the release; re-running when already current is a safe no-op.
- **Keep the backup** — the snapshot under `~/.hq/backups` is the only easy revert path; don't skip it on the user's behalf.

## See also

- `/sync-registry` — refresh skill/worker indexes
- `/promote` — publish your local changes
