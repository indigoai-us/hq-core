---
name: hq-sync
description: Run a full bidirectional sync for cloud-backed HQ companies.
allowed-tools: Read, Bash(bash .claude/skills/hq-sync/scripts/hq-sync-run.sh:*), Bash(hq daemon service self-update:*), Bash(hq daemon start:*), Bash(hq sync-core status:*)
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. Requires hq CLI."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
---

# /hq-sync — Full HQ sync from the CLI

Syncs your personal vault and every company you belong to, through the `hq`
command. `hq` decides for each one: a vault that has not moved syncs right here,
and a vault on the new sync is handed over to it. New sync runs in the
background, so its files arrive by themselves.

Sync modes, ignore rules, conflicts, the journal, session logs, and
`hq daemon`: see `core/knowledge/public/hq-core/hq-sync-model.md`.

**Args:** `$ARGUMENTS` — optional flags. Defaults: `--direction both --on-conflict keep`.

## Run it

From the HQ folder:

```bash
bash .claude/skills/hq-sync/scripts/hq-sync-run.sh $ARGUMENTS
```

Never run `hq-sync-runner` or `hq-cloud` directly. That is the old sync program,
and the server refuses it.

## Tell the user

Say what the output says, in a sentence or two, and name the companies. Do not
hand the user commands to type; the steps below are yours to run.

| Exit | Meaning | What to do |
|---|---|---|
| 0 | Everything synced, is still syncing, was handed to the new sync, or another sync was already running | Say which. This is not proof that a file is in the vault. If the output says "Not finished yet" or "did not go up", say so first, with the company and hq's reason. Only "Sent from" and "Brought to" lines are files this run moved. For "Handled by the new sync", say the files arrive by themselves, never that they are synced. |
| 1 | The sync could not start | Give the reason. |
| 2 | Not signed in | Use `/hq-login`, then run this again. |
| 3 | At least one vault did not sync | Name it and its reason. If HQ's background service is not running, offer to start it, and on a yes run `hq daemon start` and then this again. If it still does not sync, offer `/hq-bug`. |
| 4 | HQ is too old here, or the `hq` command is missing. Nothing was tried | Say HQ needs an update first and offer to do it. On a yes, run `hq daemon service self-update`, then this again, once. If `hq` is missing or the update does not take, use `/update-hq`, or ask them to update the HQ app. |

## Notes

- **After a pull**, the script refreshes the local search index and the workers registry. `hq` rebuilds the skill wrappers itself. None of these change the result.
- `--on-conflict keep` is the default, same as the HQ Desktop App. It is version-aware: identical bytes are not a conflict, a higher frontmatter `version:` wins, then the newer mtime, otherwise the cloud copy. A losing local body is parked under `.hq/conflict-backups/` and the conflict is recorded in `.hq-conflicts/index.json`. Legacy `.conflict-*` twins from older engines are folded back with `hq sync doctor --reconcile-conflicts`. Details: `core/knowledge/public/hq-core/hq-sync-model.md`.
- Auth is shared with `/deploy`, `/designate-team`, `/hq-login`, and the HQ Desktop App — single Cognito token at `~/.hq/cognito-tokens.json`.
- **Diagnosing the HQ Desktop App sync:** its log is `~/.hq/logs/hq-sync.log`, with rotated generations `hq-sync.log.1` to `.3` beside it. Read it by naming the file, for example `tail -n 200 ~/.hq/logs/hq-sync.log`. The scope guard refuses scans of `~/.hq` itself (`grep -r`, `find`), so a refused scan does not mean the log is unreadable.
- This skill syncs every vault in both directions. To push one company only, name it with `--company`: `hq sync push --company <slug> companies/<slug>/<path>`. The positional arguments of `hq sync push` are file paths, so a slug given without `--company` is read as a path and the push fails with no company specified. For a company on the new sync, `hq sync push` can hand the work over and exit 3. That is not a failure, and this command moved nothing: check with `hq sync-core status`.
- **Selective download (`syncMode`) — access ≠ download.** What a sync *downloads* is governed per-membership by `syncMode`: `all` (full bucket — the default, and what owners get on upgrade), `shared` (only your explicit ACL grants), or `custom` (an explicit prefix list). Set it with `hq daemon sync mode set <company> <all|shared|custom>` (custom takes `--paths <csv>`) and narrow an existing local tree with `hq sync narrow`. This is purely about local footprint — it does **not** change your *access*. Owners always sync as `all` regardless of the stored mode; admins stay grant-scoped for sync; `shared`/`custom` just stop a sync from materializing the whole vault locally. The scope is resolved per company in hq-cloud `src/sync/pull-scope.ts::resolvePullScope` (degrades to `all` on any error so a transient failure never prunes the tree). To reach a file you have access to but didn't download, use `hq files browse`/`cat`/`search`/`get` (see the `hq-files` skill) — no full sync required.
- **Pins keep an on-demand `get` from being pruned.** `hq files get <path>` materializes a path and records it in `<hqRoot>/.hq/pins.json`; `resolvePullScope` unions a company's pins into its `shared`/`custom` pull scope, so a got-file survives subsequent scoped syncs instead of being deleted as an out-of-scope orphan.
- **Local deletes stay local (safe deletes).** In a company with safe deletes on, deleting a synced file or folder on this computer takes it off this device only. The vault copy and teammates' copies stay, and sync does not bring it back here. This applies to every way of deleting and every role, owners and admins included. Hosted agents and Outposts still send deletes to the vault. HQ core files and folders marked required (`hq files required list`) always come back. Deleting locally is a supported way to free disk space.
  - `hq sync off --list` shows what is not syncing on this machine and why. `hq sync on <path>` brings a path back; the vault copy replaces the local one.
  - To delete for everyone, use `hq files delete <path>` (it previews and asks first), or `hq files delete --off-device [folder]` for what you already removed here. See the `hq-files` skill. Undo with `hq sync activity --batches` and `hq sync undo`.
  - `hq sync deletes status|on|off [vault]` is a per-machine switch. It is off by default on people's machines and on for hosted agents and Outposts. Turning it on needs `write` or admin access on the vault, or the owner or admin role.
- **A single missing or locked path is `/hq-access`, not a full sync.** When one path is absent or returns a 403, run `/hq-access <path>` (or `hq access <path>`): it distinguishes never-created from not-yet-downloaded from access-denied, fetches and pins the file when you have access, repairs sync when the fetch fails, and asks the prefix owner for a grant when it does not.
