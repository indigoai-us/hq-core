---
id: hq-write-tool-blocked-on-repos
title: "Write/Edit is blocked on repos/ paths — use a worktree for code"
when: write || edit || repos
on: [SessionStart]
enforcement: hard
version: 7
created: 2026-05-24
updated: 2026-12-18
source: session-learning
public: true
---

## Rule

Do NOT use Write or Edit on any file under `repos/`, including a symlink that resolves there; edit code in a git worktree under `workspace/worktrees/`.

1. A PreToolUse hook blocks these paths. There is no bypass: `HQ_BYPASS_REPO_WORKTREE` does not exist and will not be added.
2. **Code repos.** Create a worktree with the shipped helper, then edit, commit and open the PR from there. Never edit repo files in place.
   ```bash
   bash core/scripts/worktree.sh --name <kebab-slug> --source <repo-path>
   ```
   It cuts a fresh branch at `workspace/worktrees/{repo}/{name}/` off `origin/<default-branch>` and leaves the source repo untouched.
3. **`workspace/worktrees/` is the only sanctioned worktree location.** Nothing under `repos/` is a valid Edit/Write target: not a plain checkout, not a knowledge tree, not a git worktree created there. The guard has no exemptions.
4. **Knowledge does not live under `repos/`.** It lives in real directories at `personal/knowledge/` or `companies/{co}/knowledge/`, edited through that canonical path. Personal knowledge may use embedded Git. Company knowledge is a plain directory synced through its company vault: never initialize or commit Git there.
5. **A knowledge path that is a symlink into `repos/` is an invalid legacy layout.** Materialize it as a real canonical directory before editing. Do not use a Bash write workaround that preserves the symlink.

## Reference

The full text behind the Rule section above: procedure, commands, examples and edge cases.

Do NOT use the Write or Edit tool for any file under `repos/` — including symlinks that resolve there. A PreToolUse hook blocks paths such as:

1. Direct code paths like `repos/private/app/src/index.ts`
2. Any symlink that resolves into `repos/`

**Where this hook lives.** `core/hooks/PreToolUse/10-Edit,Write,MultiEdit--block-repo-edits-use-worktree.sh`, shipped with hq-core. It was contributed by `hq-pack-engineering` between v15.0.0 and the merge that absorbed that pack back into core, so every host now has the block rather than only those who installed the pack. The other hq-core path rules (`core.rules.toml` in `hq-hook`) protect `core/`, `.claude/`, and the charter — not `repos/`.

For **code repos**, you MUST use a git worktree and edit there — that is the intended (and only sanctioned) workflow for code that ships. Never edit repo files in place. Create the worktree with the shipped helper `core/scripts/worktree.sh`:

```bash
bash core/scripts/worktree.sh --name <kebab-slug> --source <repo-path>
# e.g. bash core/scripts/worktree.sh --name signals-codex --source repos/private/hq-pro
```

It cuts a fresh branch under `workspace/worktrees/{repo}/{name}/` off `origin/<default-branch>`, leaving the source repo's working tree and refs untouched. The worktree lives under `workspace/`, not `repos/`, so the Write/Edit block does not apply inside it — edit, commit, and open the PR from there. (`/personal:worktree` wraps the same script.)

Knowledge directories do not belong under `repos/`. They are real directories at
`personal/knowledge/` or `companies/{co}/knowledge/`. Personal knowledge may use
embedded Git when separate history is needed. Company knowledge is a plain
directory synced through its company vault; never initialize or commit Git there.
Edit through the canonical path:

```bash
# Personal knowledge may be versioned independently:
git -C personal/knowledge/{topic} add notes.md
git -C personal/knowledge/{topic} commit -m "update knowledge"
```

If a knowledge path is a symlink into `repos/`, it is an invalid legacy layout.
Materialize it as a real canonical directory before editing; do not use a Bash
write workaround that preserves the symlink.

**`HQ_BYPASS_REPO_WORKTREE` does not exist and will not be added.** It was once documented here as a Write-tool escape hatch; no shipped hook has ever read it, and that is now a deliberate decision rather than an outstanding task. There is no env-var bypass for this guard. Regression coverage: `core/scripts/tests/block-repo-edits-strict.test.sh` asserts that setting it changes nothing.

**There is exactly one sanctioned worktree location: `workspace/worktrees/`.** Nothing under `repos/` is a valid Edit/Write target — not a plain checkout, not a knowledge tree, and not a git worktree someone created there. The guard deliberately carries no structural exemption for "but this really is a worktree" or "but this really is a knowledge repo": each such check is a hole, and each is spoofable or liable to decay. Anything that needs to write under `repos/` creates its worktree in the sanctioned location instead — `core/scripts/worktree.sh` and the run-project orchestrator both do.

## Rationale

The hook resolves symlinks before its prefix check, so an invalid legacy knowledge
symlink that points into `repos/` still trips the block. That is correct: the write
would land in the prohibited tree. The resolution is to migrate the knowledge path
to a real directory, not bypass the guard.

The guard stays absolute rather than growing exemptions because the pressure to add them is constant and each one is permanent. The right response to "I keep hitting this" is to remove the reason: the orchestrator now creates its worktrees under `workspace/worktrees/` rather than as siblings inside `repos/`, and the active-run hooks tell you to do the same.

Do not confuse that pack hook with hq-core's own shipped path rules in `hq-hook` (`core.rules.toml`), which guard `core/`, `.claude/`, and the charter, not `repos/`.

Two distinct paths, by work type:
- **Code that ships** → a worktree (`core/scripts/worktree.sh`). The worktree gives you an isolated branch off `origin/main` under `workspace/`, so edits, commits, and the eventual PR never touch the live checkout and never hit the repos/ Write block.
- **Personal knowledge notes** → edit the real canonical directory and commit its embedded repo when configured. **Company knowledge notes** → edit the plain canonical directory and distribute changes through company vault sync.
