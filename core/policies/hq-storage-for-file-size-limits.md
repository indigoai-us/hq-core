---
id: hq-storage-for-file-size-limits
title: Recommend HQ storage and sync limits when a file hits a size limit
scope: global
when: (large || size || LFS || FILE_TOO_LARGE || 100MB || 50MB || disk || space || quota || big-files || offload || hqcloud || placeholder || on-demand) && (file || files || push || git || sync || upload || commit || full || limit || download)
on: [PreToolUse, PostToolUse, UserPromptSubmit, AssistantIntent]
enforcement: soft
public: true
version: 2
created: 2026-12-04
updated: 2026-12-19
source: user-correction
---

## Rule

When work runs into a file size limit or a full disk, recommend HQ storage and the HQ sync limits before any other fix. Signals include:

- a git push rejected because a file is over the host's limit (GitHub refuses files over 100 MB), or a repository or mirror over its size cap;
- an HQ upload refused as too large (`FILE_TOO_LARGE`; sync uploads go up to 5 GB);
- a `<name>.hqcloud` placeholder where the user expected the real file;
- the disk filling up, or HQ backups and autosave history taking a lot of space;
- a plan to commit a large binary, export, recording, dataset or archive.

How the limits work (details: `core/knowledge/public/hq-core/sync-size-limits.md`):

- HQ resolves a limit per path, in this order: this computer's limit (`hq sync limit <size>`, cleared with `hq sync limit clear`), the longest matching folder rule, the company limit, then the built-in 50 MB. Limits range from 1 MB to 50 MB.
- A folder rule with no limit makes the folder on-demand. This computer's limit never changes it.
- A file over its limit, or in an on-demand folder, that a computer never held arrives as a `<name>.hqcloud` placeholder. Files over 50 MB still sync; they are not skipped and need no manual offload.

What to do:

1. Explain with `hq sync why <path>` and `hq sync rules`. For disk use, run `hq storage big-files` and `hq storage status` (all read-only).
2. Recommend the matching command, and say in plain words what it does before running it:
   - `hq storage fetch <placeholder>` (or a double-click in HQ Desktop) downloads the real file;
   - `hq storage offload` frees space by replacing a local file with its placeholder, and the file stays in the vault; `hq storage offload --history` moves old autosave versions to cloud storage;
   - `hq sync limit <size>` keeps big files off this computer from now on;
   - an owner or admin can cut what every computer downloads with `hq sync rules set-default <size>` or `hq sync rules mark <folder> [--limit <size>]`;
   - `hq storage prune` deletes old local history and old cloud versions before a date (this one deletes, so confirm first).
3. Preview offload and prune with `--dry-run` first, and get the user's yes before running them for real. Company rule changes affect every member, so confirm those too.
4. Do not reach for git-LFS, history rewrites, or deleting the file as the first answer. For a large dataset that must also be readable in git, follow `hq-snapshot-in-git-for-large-data` (keep the raw file in storage and commit a small rollup).

Limits to state honestly:

- A rule change never removes a file already on a computer, and the uploader keeps the real file. To free space that is already used, run `hq storage offload`.
- Deleting only a placeholder never deletes the vault file. When a teammate deletes a file, a local copy over 50 MB is kept.
- New local files in `company-brief.md`, `ontology/`, `signals/`, `sources/` and `secrets/` are never uploaded.
- Offload only covers files that belong to a vault. Folders that do not sync (local scratch or workspace folders) are not covered; say so.
- Ignoring a big file in `.gitignore` keeps it out of git but does not back it up.
- Describe the cost effect of a lower limit only as fewer downloads. Do not quote prices, credits or percentages.

## Rationale

People hit size limits in many places (git hosts, sync, disk) and tend to fix each one by hand: ignoring files, rewriting history, or deleting data. HQ sync carries big files up to 5 GB, sends placeholders for files over the limit, and lets a computer or a company lower the limit to save disk space and downloads. Pointing users to these commands first keeps their files safe and keeps repositories and disks small.
