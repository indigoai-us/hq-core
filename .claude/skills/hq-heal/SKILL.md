---
name: hq-heal
description: Triage and repair HQ session errors such as hook crashes, sync conflicts, or MCP failures.
allowed-tools: Read, Write, Edit, Bash, Bash(hq core git-pack-extension-check:*), Bash(bash core/scripts/git-icon-file-check.sh:*), Bash(bash core/scripts/hq-root-git-reinit.sh:*), Glob, Grep, AskUserQuestion
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. Requires hq CLI."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
---

# HQ Heal — Session Error Triage

When a Claude Code or Codex session in HQ surfaces an error, run this skill to classify the error, run targeted diagnostics, and either apply a safe fix automatically or surface a numbered fix proposal for confirmation. Writes a heal report under `workspace/reports/hq-heal/`.

**User input:** `$ARGUMENTS`

## Arguments

The first argument shapes how the error is collected. Everything after the flag (or the whole string if no flag is present) is treated as the error text.

- `(no args)` → use `AskUserQuestion` to ask the user to paste the error text.
- `<free text>` → treat the entire argument string as the error text.
- `--last-session` → scan the most recent JSONL under `~/.claude/projects/-Users-*-Documents-HQ/` for the trailing error (uses the streaming Python pattern from `.claude/skills/recover-session/SKILL.md` step 3 — never read the full file).
- `--class <name>` → skip classification and jump straight to the diagnostics recipe for that class. Valid: `autocompact`, `hook`, `sandbox-network`, `sync`, `work-registry`, `denylist`, `mcp`, `qmd`, `reindex`, `symlink`, `git-root`, `git-object-store`, `plan-mode`, `unknown`.
- `--dry-run` → diagnose and propose but do not apply any fix.
- `--no-bug` → suppress the automatic `/hq-bug` filing step. By default, every heal run files a bug so HQ engineering accumulates signal on which error classes are recurring (see Step 6).
- `--allow-core` → permit the apply step to edit files under `core/` (the hook-protected mirror) by prefixing the offending Write/Edit/Bash call with `HQ_BYPASS_CORE_PROTECT=1`. Off by default — heal will refuse a core edit and require this flag to be passed, even when the user confirms the numbered fix. Always documented in the heal report and the filed bug (see Step 5 + Step 6).

## Process

### 1. Capture the error text

If `$ARGUMENTS` is empty, ask: *"Paste the error message you're seeing (or describe what went wrong)."* Wait for response, treat that as the error text.

If `--last-session`, run a Python streaming extract that scans the last 200 lines of the most recently modified JSONL for any of these signals: `Prompt is too long`, `Conversation too long`, `Error during compaction`, `Autocompact is thrashing`, `permission denied`, `EACCES`, `hook .* failed`, `block-hq-root-git-mutation`, `MCP server .* failed`, `qmd: error`, `reindex.sh.*abort` (legacy `master-sync.sh.*abort`), `FILES_PRESIGN_STALE_UPLOAD_FORBIDDEN`, `resend_full_scheduled`, `manifest.*throttled`, `fetch failed`, `connect EPERM`, `EPERM`, or `WORK_REGISTRY_DISABLED`. Capture the matched line plus 2 lines of surrounding context. Truncate to 2 KB.

Store the resulting text in a local variable called `ERR`.

### 2. Classify the error

Unless `--class` is set, walk the pattern table top-to-bottom; first match wins. The classifier is pure pattern matching on `ERR` — do not load any other HQ context yet.

| Class | Triggers (case-insensitive substring or regex on `ERR`) |
|---|---|
| `autocompact` | `Autocompact is thrashing`, `Prompt is too long`, `Conversation too long`, `Error during compaction`, `context refilled to the limit` |
| `hook` | `hook .* failed`, `PreToolUse .* blocked`, `PostToolUse hook`, `hook-gate.sh`, `non-zero exit from hook` |
| `sandbox-network` | `connect EPERM`, `EPERM .*:443`, `CODEX_SANDBOX_NETWORK_DISABLED`, `sandbox.*(network|egress)` — the OS refused an outbound HTTPS connect, or a write outside the workspace, under a Codex or ChatGPT desktop app sandbox. A bare `fetch failed` with no EPERM underneath is NOT this class: it stays with `sync` (offline, refused, timeout) |
| `sync` | `hq sync .* conflict`, `conflictPath`, `resolve-conflicts`, `hq-sync.*error`, `originalPath.*conflict`, `FILES_PRESIGN_STALE_UPLOAD_FORBIDDEN`, `resend_full_scheduled`, `manifest.*throttled` |
| `work-registry` | `WORK_REGISTRY_DISABLED`, `work-mesh.*register.*AUTH_DENIED`, `register.*quarantined.*AUTH_DENIED` — a work-mesh session register was refused. Older hq-cli versions (before 5.345.150) recorded the company's work registry being off as `AUTH_DENIED` in the outbox |
| `access` | `caller lacks '.*' on '.*'`, `403 Forbidden`, `Access denied`, `AccessDenied`, `no such key`, `NoSuchKey`, `not found` (when the path is under `companies/`) |
| `denylist` | `Read access blocked`, `denied by settings`, `~/.ssh`, `~/.aws/credentials`, `~/.zshrc`, `permission rule .* deny` |
| `mcp` | `MCP server .* (failed|disconnected|timeout)`, `Error connecting to MCP`, `tool .* not found` (when the tool name matches a known MCP) |
| `qmd` | `qmd: error`, `qmd .* index`, `collection .* not found`, `qmd update` failures |
| `reindex` | `reindex.sh`, `master-sync.sh`, `duplicate worker id`, `personal/<type>/<entry>.*already exists` |
| `symlink` | `Too many levels of symbolic links`, `ELOOP`, `dangling symlink`, `readlink: .* No such file` |
| `git-object-store` | `unable to read tree`, `bad tree object`, `cannot read commit object`, `invalid sha1 pointer`, `fatal: bad object`, `object file .* is empty`, `packfile .* (cannot|does not)`, `Error building trees`, `invalid object [0-7]+ [0-9a-f]+`, `badRefName`, `bad sha1 file`, `Icon\r` |
| `git-root` | `block-hq-root-git-mutation`, `git .* blocked from HQ root`, `HQ_ALLOW_HQ_ROOT_GIT` |
| `plan-mode` | `plan mode`, `ExitPlanMode required`, `cannot Edit in plan mode` |
| `unknown` | (no match) |

Bind `CLASS` to the matched class name.

### 3. Run the diagnostics recipe for `CLASS`

Each recipe is intentionally narrow: a small, parallel set of reads and shell probes that gather just enough state to propose a fix. Never load company knowledge, INDEX.md, or `companies/manifest.yaml` here — heal stays HQ-internal.

#### `autocompact`
Parallel checks:
- `wc -l ~/.claude/projects/-Users-*-Documents-HQ/*.jsonl 2>/dev/null | tail -5` — recent session sizes
- `du -sh ~/.claude/projects/-Users-*-Documents-HQ/ 2>/dev/null` — total session bloat
- `ls -lhS workspace/threads/*.json 2>/dev/null | head -3` — large thread files
- If `--last-session` was used, identify the single largest tool result in the matched JSONL (Python streaming, return tool name + size only)

Fix proposals (ranked):
1. `/clear` and resume work — fastest if the session has accumulated stale tool results
2. `/recover-session --session <uuid>` — reconstruct a thread from the dead JSONL, then start fresh
3. Identify the offending tool call and recommend a smaller-scope alternative (e.g. `qmd search -c hq-infra <term>` instead of reading a multi-MB INDEX, or `Read` with `offset:`/`limit:` instead of full-file reads)
4. If a file repeatedly bloats context, propose moving it out of auto-load paths (e.g. very large `INDEX.md`, `quick-reference.md`)

#### `hook`
First diagnostic step — run `hq doctor`, the authoritative hook wiring/firing
diagnostic (US-012):
- `hq doctor` (or `hq doctor --json` for machine-readable findings) — it enumerates
  every hook registration across Claude/Codex/Grok, verifies the referenced
  scripts exist and are executable, checks three-profile membership, and reports
  via the runtime probe whether hooks actually fired this session. Read its
  `FAIL`/`UNKNOWN` results and their `remediation` fields to target the checks
  below. For a deeper confirmation that a specific guard actually blocks, run
  `hq doctor --deep-test`.
- If `hq doctor` is unavailable (older HQ without the CLI command), fall back to
  `bash core/scripts/check-hq-hooks.sh --root . --require-ledger`, which degrades
  to the same check inline.

Then the targeted parallel checks:
- `cat .claude/settings.json | grep -E '"(PreToolUse|PostToolUse|SessionStart|Stop|PreCompact)"' | head` — confirm hook chain is intact
- `echo "HQ_HOOK_PROFILE=$HQ_HOOK_PROFILE  HQ_DISABLED_HOOKS=$HQ_DISABLED_HOOKS"`
- Grep `ERR` for the hook script name; if found, `ls -la .claude/hooks/<name>.sh` and read its first 40 lines
- **Stale shadowing CLI install** (feedback e49ce279): if `ERR` says `unknown command 'lanes'`, `needs hq-cli >= X (found Y)`, or `hq CLI is missing from PATH`, run `command -v hq`, `ls -l "$(command -v hq)"` and `HQ_NO_UPDATE_CHECK=1 hq --version`. A wrapper such as `~/.local/bin/hq` that execs `$HOME/Library/pnpm/hq` means two installs exist (pnpm and npm-global, or a stale `~/.local` copy next to the auto-updated one). List them: `pnpm ls -g @indigoai-us/hq-cli 2>/dev/null`, `npm ls -g @indigoai-us/hq-cli --depth=0 2>/dev/null`, `ls "$HOME/Library/Application Support/Indigo HQ/toolchain/npm-global/bin/hq" 2>/dev/null`. The copy that `command -v hq` resolves to is the one the hooks run; `hq doctor`'s self-update only refreshes the npm copy, so updating a different install leaves the floor check failing.

Fix proposals:
1. If `hq doctor` flagged a mechanical wiring defect (a lost executable bit, a hook missing from some gate profiles, an unregistered on-disk hook), propose `hq doctor --fix` — it applies only the allowlisted safe repairs behind a backup, a diff preview, and a dirty-tree refusal, then re-checks
2. Temporarily disable the failing hook: `export HQ_DISABLED_HOOKS=<name>` for the next session — emit the export line, do not run it
3. Switch profile: `export HQ_HOOK_PROFILE=minimal` — useful for hook-storm scenarios
4. Patch the hook script if the bug is local and obvious (e.g. missing `2>/dev/null`, unquoted path, missing `mkdir -p`) — apply via Edit only if the fix is one or two lines, otherwise propose
5. If the failing hook is `reindex.sh` (or legacy `master-sync.sh`), escalate to the `reindex` recipe instead
6. **CLI restore (supply-chain):** if `ERR` mentions `hq-pnpm-min-release-age-supply-chain`, `block-unsafe-package-install`, or a blocked `npm install -g @indigoai-us/hq-cli`, the CLI is missing or was removed as a duplicate. Do **not** retry npm — PreToolUse blocks it because npm cannot honor `minimumReleaseAge`. Restore with:

   ```
   pnpm add -g @indigoai-us/hq-cli@latest --config.minimumReleaseAge=1440
   ```

   Then confirm `command -v hq` and `HQ_NO_UPDATE_CHECK=1 hq --version`. If pnpm is missing, install pnpm first. An explicit version pin (`npm install -g @indigoai-us/hq-cli@<x.y.z>`) is the only npm fallback; `@latest` is never the restore command.
7. **Stale shadowing install** (the diagnostic above found two copies): update the install that `command -v hq` resolves to. A pnpm wrapper takes the pnpm restore command from item 6; an npm-global or toolchain copy takes the explicit version pin. Do not update the other copy and re-run the check, and do not delete the wrapper unless the user confirms; record both paths and versions in the heal report.

#### `sandbox-network`

`fetch failed` from `hq sync`, `/hq-sync`, `/hq-share`, or any `hq` cloud command, with
`connect EPERM …:443` underneath it, is not an outage. It is the host sandbox denying
outbound network. DNS resolves, the TCP connect is refused by the OS, and Node's fetch
wraps it as `fetch failed`. The same sandbox denies writes outside the workspace, which
is why `~/.hq` lock, package-use lease, and telemetry warnings arrive together with it.

First rule out a real outage. If `ERR` carries `ENOTFOUND`, `EAI_AGAIN`, `ECONNREFUSED`,
`ETIMEDOUT`, `ECONNRESET`, or `EHOSTUNREACH` and no `EPERM`, this is not the sandbox:
reclassify as `sync` and follow that recipe's transient-network advice (run `/hq-sync`
again after connectivity recovers). The same applies to a bare `fetch failed` with no
code underneath: treat it as `sync` unless a host check below proves the sandbox.

Only with `EPERM` on `connect` (or `CODEX_SANDBOX_NETWORK_DISABLED` set) continue here,
and do not propose a retry. Confirm the host first:

- `env | grep -E '^CODEX_(SANDBOX|SESSION_ID|SANDBOX_NETWORK_DISABLED)'`
- `bash core/scripts/lib/detect-codex.sh; echo "codex-host exit: $?"`
- `grep -nE '^(sandbox_mode|approval_policy)|network_access' .codex/config.toml`
- `HQ_NO_UPDATE_CHECK=1 hq whoami 2>&1 | tail -3` (a `fetch failed` here confirms every HTTPS call is blocked, not just sync)

When the host is Codex or the ChatGPT desktop app, report the cause in one line and
propose exactly these fixes, in this order:

1. In the ChatGPT desktop app, open the permission control under the message box for
   this chat and switch it to **Full access**, then run `/hq-sync` again. Ask for
   approval and Approve for me run commands in the `workspace-write` sandbox, which
   keeps network off; on macOS the `network_access = true` key in HQ's
   `.codex/config.toml` is not honored by that sandbox. Full access is the mode HQ
   ships in its own config (`sandbox_mode = "danger-full-access"`).
2. If Full access is greyed out or the user prefers not to change the chat mode, run
   the sync outside the sandbox: `hq sync` in Terminal, or the HQ Sync menubar app.
   Both use the same sync engine and are never sandboxed.

If the host is not Codex and the error still carries `EPERM` on `connect`, name the
blocker instead: a corporate proxy, VPN, or endpoint agent that refuses outbound 443
for `node`. Point the user at their network admin with the host and port from the
error, and do not claim the sync will succeed on retry.

#### `sync`

Branch the recovery on the actual sync signal. First inspect the conflict ledger:

- `[ -f workspace/sync/conflicts.json ] && wc -l workspace/sync/conflicts.json`
- `ls workspace/sync/conflicts/ 2>/dev/null | head`

When the ledger contains conflict paths, report the count and sample paths, then
propose `/resolve-conflicts`. Apply the *learned rule* from charter: keep local
when `originalPath` is a symlink or an auto-generated artifact (registries,
INDEX).

`FILES_PRESIGN_STALE_UPLOAD_FORBIDDEN`, `resend_full_scheduled`, and
`manifest.*throttled` can occur without any conflict-ledger row. In that case,
do not propose `/resolve-conflicts` as the repair. Use `/hq-sync` to inspect the
`all-complete` summary and each company's status; `partial` plus `transient`
diagnostics identifies retryable interruption. For a transient network result,
tell the user to run `/hq-sync` again after connectivity recovers. Report any
remaining non-complete company status instead of claiming success.

#### `work-registry`
The company's work registry is off, so HQ refuses to register work sessions for it. This is a company setting, not a permission problem with the user. It defaults to off until a company owner turns it on. Older hq-cli versions reported it as `AUTH_DENIED`.

Diagnostics:
- `hq company --company <slug> settings get` shows both work tracking switches to an owner or admin (`workRegistryEnabled` and `workMeshLiveEnabled`).
- `hq members list` confirms whether the user is the company owner.

Fix proposals:
1. If the user is the company owner: `hq company --company <slug> settings set --work-registry-enabled true`. Work tracking also needs live tracking on; if `settings get` shows it off, add `--work-mesh-live-enabled true`. Then each person runs `hq mesh context requeue` once to resend the sessions held on their machine.
2. If the user is not the owner: tell them the company's work registry is off and only a company owner can turn it on with the command above. Do not retry or requeue until it is on; the ops will be refused again.

#### `access`

A vault path could not be found or opened. Do not diagnose this by hand — the
`/hq-access` skill owns the full ladder.

Run `/hq-access <path>` (or `hq access <path> --json` directly). It resolves the
target, reports one of `never-existed`, `local`, `not-synced`, or `no-access`,
fetches and pins the file when the caller has access, repairs sync when the
fetch fails, and asks the prefix owner for a read grant after exactly one
confirmation. Record its outcome in the heal report and stop; there is no
separate heal fix for this class.

#### `denylist`
Checks:
- Extract the blocked path from `ERR`
- `grep -nE '"deny"|"Read"' .claude/settings.json | head -20`

Fix proposal: explain the rule (`Sensitive Path Deny Lists` from charter), and offer a safe alternative — e.g. ask the user to paste the value, use `hq-secrets`, or for rc-file edits use append-only `printf >>` / pattern-delete `sed '/pat/d'`. Never propose removing the deny rule.

#### `mcp`
Checks:
- `[ -f .mcp.json ] && jq -r '.mcpServers | keys[]' .mcp.json 2>/dev/null`
- `ps aux | grep -iE 'mcp|claude' | grep -v grep | head -5`
- Pull the MCP name from `ERR` if present

Fix proposals:
1. Restart the MCP server (instructions depend on the server — `superhuman-mail`, `vyg-db-mcp`, `Claude_Preview`, etc.)
2. Re-auth if the failure is `401 / unauthorized`
3. If the server isn't listed in `.mcp.json`, surface that it isn't configured for this project

#### `qmd`
Checks:
- `which qmd && qmd --version 2>/dev/null`
- `qmd collections 2>/dev/null | head -20`
- `[ -d .qmd ] && du -sh .qmd 2>/dev/null`

Fix proposal: `qmd update 2>/dev/null || true`. If a specific collection is missing, surface its expected path and offer to re-add it.

#### `reindex`
Apply the learned rule from charter: trace `core/<type>` symlinks back to `personal/<type>/` and look for `find -L` recursion into `_overrides/` or other stale mirrored snapshots.

Checks:
- `find -L core/workers core/policies -maxdepth 3 -type d -name '_overrides' 2>/dev/null | head`
- `ls -la personal/workers/ personal/policies/ 2>/dev/null | head -20`
- `tail -30 workspace/logs/reindex.log 2>/dev/null` (if present)

Fix proposal: remove stale `_overrides/` snapshots (with `--dry-run` first), or patch `hq core generate-workers-registry` in `hq-cli` to skip `*/_overrides/*` if not already patched. Surface the exact rm command for user confirmation — do not auto-remove.

#### `symlink`
Checks:
- Grep `ERR` for the broken path; if found, `ls -la <path>` and `readlink <path>`
- Common legitimate HQ symlinks to verify: `AGENTS.md` and `.claude/skills/personal:*`
- Company knowledge under `companies/*/knowledge/` must be a plain real directory with no embedded Git metadata or symlink. Personal knowledge may be a real directory with embedded Git. Under `core/knowledge/`, a package-managed link into `core/packages/*/knowledge/` is valid; a link to a separate git repository is a migration violation.

Fix proposal: for legitimate non-knowledge links, re-create the symlink with an absolute path under `$HOME/Documents/HQ/` only if the target is unambiguous. For knowledge, materialize the content at the canonical path and verify it is not a symlink.

#### `git-object-store`
These errors read like history loss, so the instinct is to reach for `git gc`, a reclone, or `--prune`. Do NOT start there — check for a mechanical cause first, because the most common one destroys nothing and is repaired by a rename.

**macOS `Icon\r` files inside `.git`.** If `ERR` mentions `Error building trees`, `invalid object`, `badRefName`, `bad sha1 file`, or `Icon\r`, run this probe before the pack check (report-only; it never deletes without `--fix`):

```bash
bash core/scripts/git-icon-file-check.sh --root .
```

Finder writes a file named `Icon` plus a carriage return into folders with a custom icon, and iCloud Desktop & Documents sync copies them into `.git/refs`, `.git/objects/xx` and `.git/logs`. The working-tree `.gitignore` does not reach inside `.git`. Git then reports `badRefName` and `bad sha1 file`, and when a loose object went missing at the same time every commit fails with `invalid object ... Error building trees`.

- Exit 0 → no `Icon\r` files and no index entry is missing its object. Continue with the pack check that follows.
- Exit 2 → show the user the reported files and missing objects and propose `--fix` as a numbered fix. On confirmation, run `bash core/scripts/git-icon-file-check.sh --root . --fix`. It deletes only files named exactly `Icon\r` under `.git`, runs `git fsck`, and restores a missing blob with `git hash-object -w` only when the working file hashes to exactly that id. It never writes an object from a file that differs. Exit 0 means `git fsck` is clean; exit 2 lists what is still broken. Do not run `git gc --prune` on what remains.
- Never hand-roll `find .git -name 'Icon*' -delete`: that glob also matches real files such as `Icons`.
- When the probe prints `warning: ... iCloud`, tell the user the files will come back until the HQ folder moves out of Desktop and Documents (for example to `~/hq`) or "Desktop & Documents Folders" is turned off in iCloud Drive settings.

Then run the pack probe (report-only; it never renames without `--fix`):

```bash
hq core git-pack-extension-check --root .
```

A packfile set is three files sharing a basename — `pack-<sha>.pack`, `.idx`, `.rev` — and git pairs them **by extension**. If any one of them loses its extension, git stops seeing the whole set: the objects are still on disk byte for byte, but they become unreachable, and git reports them as missing. `git fsck` will agree they are gone and `git gc` cannot help, because nothing is corrupt.

- Exit 0 → the pack set is intact; this is a different problem. Go on to `git fsck --full`, check `.git/objects/info/alternates`, and look for genuinely truncated or zero-length loose objects.
- Exit 2 → an orphan was found. Show the user the reported filename and propose the rename as a numbered fix. On confirmation, re-run with `--fix`, then verify with `git -C <root> fsck` and `git -C <root> status`.

If the probe is clean but the index still reports a stale cached tree, `git read-tree HEAD` rebuilds the index from HEAD without touching working files (it does unstage anything currently staged).

Worth surfacing to the user: git never writes an extensionless `pack-*` file, so if one exists, something outside git renamed it. On macOS that usually means a folder-level sync or backup agent walking the tree — the same class of tool that scatters `Icon\r` files. Ask whether the HQ root sits inside iCloud Drive, Dropbox, or a backup target, since the repair will not hold if the cause is still running.

#### `git-root`
Surface the `block-hq-root-git-mutation` rule (enforced natively by `hq-hook`). Show the user the correct invocation form: `git -C /abs/path <cmd>` or `( cd /abs/path && git <cmd> )` or `gh ... -R owner/repo`. For sanctioned HQ-internal git work, surface `HQ_ALLOW_HQ_ROOT_GIT=1 git ...`. No file mutations.

If the HQ root's `.git` is missing, or the HQ root records nested company or project repos as gitlinks (mode `160000`), never hand-roll `git init && git add -A`: that records every nested repo as a gitlink with no `.gitmodules`. Use the helper instead:

```bash
bash core/scripts/hq-root-git-reinit.sh --check    # report gitlinks (exit 2 when found)
bash core/scripts/hq-root-git-reinit.sh --reinit   # .git is missing: init, exclude nested repos, commit
bash core/scripts/hq-root-git-reinit.sh --repair   # gitlinks already recorded: index-only removal + exclude
```

Propose `--reinit` or `--repair` as a numbered fix and run it only after the user confirms. Nested repos are listed in `.git/info/exclude`; their files and history are not touched.

#### `plan-mode`
Surface: in plan mode, the model can Read/Glob/Grep but cannot Edit/Write. To exit, call `ExitPlanMode` (deferred tool — load via ToolSearch). No file mutations needed; this is purely an explainer.

#### `unknown`
Run a minimal triage:
- `bash core/scripts/hq-session.sh 2>/dev/null` (if present) to dump session context
- `git -C . status --short | head -10`
- `hq whoami 2>/dev/null` to confirm identity

Then ask the user three numbered follow-up questions via `AskUserQuestion`:
1. When did the error first appear (this turn / earlier in session / right at session start)?
2. Has anything in HQ changed recently (`/update-hq`, new hook, new policy)?
3. Does the error reproduce in a fresh session (run `bash .claude/skills/hq-heal/hq-heal.sh --bare "<error>"` to test)?

### 4. Propose the fix

Format the proposal as a numbered list (1-4 options max), one option per line, with the safest option first. Always include an explicit "Do nothing — just save report" choice.

If `--dry-run` was passed, skip the apply step entirely; report the proposed fix and stop.

Otherwise, use `AskUserQuestion` to surface the numbered options. Wait for the answer. Apply the chosen fix only.

**Safety rules for the apply step:**
- Never auto-edit policies, hooks, or `core.yaml` without explicit user confirmation
- Never delete files — surface the rm command and let the user run it
- Never run `git push`, `git reset --hard`, or any rc-file rewrite
- Never read sensitive deny-listed paths even to diagnose
- For multi-step fixes, apply one step, re-run a minimal diagnostic, then proceed

**Core-divergence handling (`core/` mirror):**
- HQ's `core/` tree is mechanically write-blocked by `hq-hook` path rules (`core.rules.toml`) because it is a downstream mirror of `hq-core`. Heal usually routes fixes through `personal/<type>/<name>/` (read directly from `personal/` — the old symlink mirror into `core/` was retired) or co-locates with a skill (`.claude/skills/<name>/`) — never into `core/` directly.
- Genuine exception: the failing artifact *is* a core file (a broken `core/scripts/*.sh` hook helper, a stale `core/policies/<name>.md`, etc.) and the fix cannot land anywhere else. In that case:
  1. The numbered proposal must call out that the fix diverges from upstream — exact files listed
  2. The user must have passed `--allow-core` (the flag is the explicit acknowledgment that this divergence is intentional)
  3. Each individual Write/Edit/Bash call that touches a `core/` path must be prefixed with `HQ_BYPASS_CORE_PROTECT=1`
  4. The heal report (Step 5) gets a `## Core divergence` section listing every `core/` path touched, the old content (first 30 lines), and the new content (first 30 lines)
  5. The auto-filed bug (Step 6) is escalated from `bug` to `feature` if the divergence implies a policy / hook change upstream wants — the body explicitly names which upstream file needs the corresponding patch in `hq-core`
- If `--allow-core` is missing and the only viable fix is a `core/` edit, do not apply anything — surface the proposed diff in the report (as a *would-have-applied* block) and stop with a one-liner telling the user to re-invoke `/hq-heal --allow-core <same args>`.

### 5. Write the heal report

Path: `workspace/reports/hq-heal/{YYYYMMDD-HHMMSS}-{class}.md`.

Template:

```markdown
# HQ Heal Report — {class}

Timestamp: {iso8601}
Session: {session_id_or_unknown}
Triggered by: /hq-heal {$ARGUMENTS first 80 chars}

## Error captured

```
{ERR, max 2 KB}
```

## Classification

{class} — matched on `{trigger_phrase}`

## Diagnostics

{output of the recipe checks, max 3 KB}

## Fix proposed

{numbered options shown to user}

## Fix applied

{user's chosen option, or "dry-run — none applied" if --dry-run}

## Outcome

{1-3 sentences: did the proposed fix resolve, was a follow-up needed, what to watch next session}

## Core divergence

{omit this section unless --allow-core was passed AND a core/ path was touched. List every core/ file touched, the old content (first 30 lines), the new content (first 30 lines), and a 1-line justification for why the fix could not land in personal/ or a co-located skill folder.}
```

Append a one-line entry to `workspace/reports/hq-heal/INDEX.md` (create if missing) with the timestamp, class, and outcome status.

### 6. File an HQ bug (default on)

Unless `--no-bug` was passed, file a bug report via the `/hq-bug` skill so HQ engineering accumulates signal on which error classes are recurring and which heal flows actually fixed them. This step runs **after** the heal report has been written so the report path can be referenced from the bug body.

Build the bug as follows:

- **Type**: `bug` by default. Escalate to `feature` if the fix touched `core/` (i.e. the `## Core divergence` section is non-empty) — the engineering follow-up needed is an upstream patch, which is a feature ask, not a bug report
- **Title**: `hq-heal: {class} — {one-line summary of the fix applied}` (truncate the summary to keep the whole title under 80 chars)
- **Body sections** (the `/hq-bug` skill assembles its own four-section template; heal augments by setting `$ARGUMENTS` to a single line so the skill captures the right title, and by ensuring the rendered body references the heal report path verbatim):
  - The heal report path: `workspace/reports/hq-heal/{filename}.md` — engineering reads this for the raw error, classification, diagnostics, and applied fix
  - The error class
  - The fix that was applied (or `dry-run — none applied`)
  - If `## Core divergence` was set, the list of `core/` files touched + the upstream `hq-core` path they map to (e.g. `core/scripts/<name>.sh` → `https://github.com/indigoai-us/hq-core/blob/main/core/scripts/<name>.sh`)

Invocation: call the `/hq-bug` skill via the `Skill` tool with the bug type and title as args. Do not shell out to `hq feedback` directly — `/hq-bug` already wraps the CLI with the right body-file allocation, CWD capture, and session-context assembly.

If the `/hq-bug` skill is missing on this HQ (e.g. running an older release), fall back to a single-line stderr notice in the heal report's `## Outcome` section: *"hq-bug filing skipped — `/hq-bug` skill not installed."* Do not block the heal flow on bug-filing failure — heal report is the durable artifact, bug filing is secondary signal.

If `--dry-run` was passed at invocation, also skip the bug-filing step — dry-run is observation only.

### 7. Surface the next step

Print a short, four-line summary to the user:

```
Heal complete — class: {class}
Applied: {what was done, or "nothing — dry-run"}
Report:  workspace/reports/hq-heal/{filename}.md
Bug:     {hq-bug URL or 'skipped (--no-bug)' or 'skipped (dry-run)' or 'skipped (/hq-bug missing)'}
```

If `--allow-core` was used and the `## Core divergence` section was written, append one extra line: *"Core divergence noted — `{N}` `core/` files touched. Upstream patch needed in hq-core."*

If the proposed fix requires re-launching the session (e.g. autocompact, reindex), append: *"Re-launch suggestion: `bash .claude/skills/hq-heal/hq-heal.sh --resume`"* and stop.

## Rules

- Heal stays HQ-internal — never load `companies/*/knowledge/`, `companies/manifest.yaml` body, INDEX.md, or `handoff.json`
- Never read sensitive deny-listed paths under any circumstance, even when classifying a `denylist` error
- Recipe context budget is 5 KB per class — if a probe would return more, summarize
- The classifier is pure pattern matching — do not run subagents or do any HQ-wide search before classification
- Never auto-apply fixes for `denylist`, `git-root`, `reindex`, or `git-object-store` classes — always require user confirmation, the consequences are too broad. For `git-object-store` the probe is safe to run unattended because it only reports; it is the `--fix` rename that needs confirmation
- Never restore the `hq` CLI with `npm install -g @indigoai-us/hq-cli@latest`. That command is blocked by `hq-pnpm-min-release-age-supply-chain`. Use `pnpm add -g @indigoai-us/hq-cli@latest --config.minimumReleaseAge=1440`.
- The heal report is the single durable artifact — it is what `/handoff` and future `/hq-heal` invocations consult to detect repeat failures
- The `/hq-bug` filing in Step 6 is the *signal* artifact — durable artifact stays local, signal goes to HQ engineering so recurring error classes get systemized fixes upstream. `--no-bug` suppresses the filing only; the report still writes
- Core-mirror writes are off by default. The `--allow-core` flag is required even when the user explicitly confirms a fix that touches `core/`. This is intentional friction — the bypass should be auditable per-invocation, not implicit
- This skill must remain runnable in `--bare` mode (no hooks, no MCPs) so it stays usable when hooks or MCPs are the failure mode being diagnosed
- Companion to `/recover-session` (post-mortem on a dead JSONL) — `/hq-heal` is mid-session triage and may invoke `/recover-session` as its fix for the `autocompact` class
- Promotion: this skill lives at `.claude/skills/hq-heal/` locally; to ship it to other HQs, stage it in the hq-core staging repo and publish via `/promote-hq-core` per the `staging-promotion-required` policy
- The launcher `hq-heal.sh` is co-located with the skill (`.claude/skills/hq-heal/hq-heal.sh`) rather than placed under `core/scripts/`, because `core/` is hook-protected (`block-core-writes`) — promotion happens via the staging hop, not direct writes

## Why this exists

HQ users hit a recurring class of errors that look scary but are well-understood once classified — autocompact thrashing, hook crashes, sync conflicts, deny-list blocks, reindex aborts. Without a healer, the recovery path is for the user to switch terminals, paste the error into a fresh Claude session, and hope the new session figures out what to do. `/hq-heal` collapses that into one slash command with a known-good triage recipe per error class, and a companion launcher (`.claude/skills/hq-heal/hq-heal.sh`) for the case where the current session is too wedged to invoke the slash command at all.

## See also

- `/resolve-conflicts` — pick local/cloud on a conflict
- `/recover-session` — restore a lost session
