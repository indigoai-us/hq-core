---
id: hq-sync-codex-validation-and-conflict-resolution
title: Validate HQ Sync from Codex with the HQ Desktop App-equivalent root and compare conflict files
when: sync
on: [UserPromptSubmit, AssistantIntent]
enforcement: soft
public: true
version: 1
created: 2026-05-17
updated: 2026-05-17
source: session-learning
---

## Rule

ALWAYS, for HQ Desktop App sync validation from Codex, run `/hq-sync --on-conflict abort` in the HQ folder the desktop app uses and read its result. For a vault on the new sync, also read:

```bash
hq sync-core status
```

Do not use plain `hq sync` for validation. It only prints help.

ALWAYS compare the original file and its `.conflict-*` counterpart before choosing a conflict resolution. The conflict index can contain duplicate or byte-identical stale entries, while the real content difference may be limited to one repeated path.

## Rationale

Captured from HQ Desktop App validation work. Desktop App behavior needs to be exercised against the same HQ root the HQ Desktop App uses, and conflict queues can contain stale or duplicate-looking entries that make bulk resolution unsafe without file comparison.
