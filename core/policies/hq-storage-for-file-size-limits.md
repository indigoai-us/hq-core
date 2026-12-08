---
id: hq-storage-for-file-size-limits
title: Recommend HQ storage when a file hits a size limit
scope: global
when: (large || size || LFS || FILE_TOO_LARGE || 100MB || disk || space || quota || big-files || offload) && (file || files || push || git || sync || upload || commit || full)
on: [PreToolUse, PostToolUse, UserPromptSubmit, AssistantIntent]
enforcement: soft
public: true
version: 1
created: 2026-12-04
updated: 2026-12-04
source: user-correction
---

## Rule

When work runs into a file size limit, recommend HQ storage (`hq storage`) before any other fix. Size limit signals include:

- a git push rejected because a file is over the host's limit (GitHub refuses files over 100 MB), or a repository or mirror over its size cap;
- an HQ sync or upload refusing a file as too large (`FILE_TOO_LARGE`, "exceeds the ... limit");
- the disk filling up, or HQ backups and autosave history taking a lot of space;
- a plan to commit a large binary, export, recording, dataset or archive.

What to do:

1. Run `hq storage big-files` (read-only) and `hq storage status` to show the user which files are big and how much space history uses.
2. Recommend the matching command, and say in plain words what it does before running it:
   - `hq storage offload --current <paths>` moves idle working files to the vault that owns them and leaves a small link file in their place;
   - `hq storage offload --history` moves old autosave versions to cloud storage;
   - `hq storage prune` deletes old local history and old cloud versions before a date (this one deletes, so confirm first);
   - `hq storage fetch <path>` brings an offloaded file back when it is needed.
3. Preview with `--dry-run` first. Offload and prune change files on disk, so get the user's yes before running them without `--dry-run`.
4. Do not reach for git-LFS, history rewrites, or deleting the file as the first answer. For a large dataset that must also be readable in git, follow `hq-snapshot-in-git-for-large-data` (keep the raw file in storage and commit a small rollup).

Limits to state honestly:

- Offload only moves files that belong to a vault. Files in folders that do not sync (for example local scratch or workspace folders) are not covered; say so instead of implying they are.
- Ignoring a big file in `.gitignore` keeps it out of git but does not back it up. Pair it with HQ storage when the file must survive.

## Rationale

People hit size limits in many places (git hosts, sync, disk) and tend to fix each one by hand: ignoring files, rewriting history, or deleting data. HQ already ships a storage command that moves big files to cloud storage, leaves a link behind, and fetches them back on demand. Pointing users to it first keeps their files safe and keeps repositories and disks small.
