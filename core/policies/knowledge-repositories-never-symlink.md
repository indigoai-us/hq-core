---
id: hq-knowledge-repositories-never-symlink
title: Knowledge directories use canonical paths and never symlinks
when: knowledge && (repo || git || symlink)
on: [PreToolUse, PostToolUse, UserPromptSubmit, AssistantIntent]
enforcement: hard
version: 2
created: 2026-08-13
updated: 2026-09-28
source: user-correction
public: true
---

## Rule

Every knowledge directory must be a real directory at its canonical HQ path — never symlink a knowledge path to a repo under `repos/` (`repos/` is code only).

- `companies/{co}/knowledge/`: plain directory, no Git metadata (syncs via tenant vault).
- `personal/knowledge/`: real directory (embedded Git allowed); `core/knowledge/` may only use package-manager links into `core/packages/*/knowledge/` (never `repos/` or worktrees).
- Existing knowledge symlinks to git repos are invalid legacy layout: migrate to plain real directories (`test -d PATH && ! test -L PATH`) after preserving files/history outside the company folder.

## Rationale

HQ cloud sync records directory symlinks as small vault markers rather than
uploading the documents behind them, so teammates receive an empty or broken
knowledge base. Symlink resolution also changes across worktrees and machines.
Real canonical directories keep sync, search, and local tools aligned. Plain
company knowledge directories prevent repository metadata from syncing to every
member's device.
