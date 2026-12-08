---
trigger: always_on
---

This is an HQ workspace. Follow the HQ charter in `.claude/CLAUDE.md` (the
same file Claude Code, Codex, Cursor, and Grok load). `AGENTS.md` at the
workspace root is a symlink to that charter, and Antigravity reads it
natively.

Antigravity does not expand the charter's `@file` import lines, so read these
files at the start of every task, in this order, and treat them as part of
the charter:

1. `.claude/personal-context.md` (always-loaded safety context)
2. `personal/CLAUDE.md` (the owner's personal overlay)

HQ skills are available as slash commands: Antigravity reads `.agents/skills`,
which is a symlink to `.claude/skills`.

HQ hook guards run natively in Google Antigravity through the Rust `hq-hook`
engine registered in `~/.gemini/config/hooks.json` by `hq reindex` (never
duplicated in workspace `.agents/hooks.json`, which would double-fire events).
`SessionStart`, `PreToolUse`, `PostToolUse`, and `Stop` (when Stop compatibility
holds) enforce company scope, secret guards, Work Mesh lifecycle, and policy
reminders automatically.

Remaining Antigravity hook gaps:

- `UserPromptSubmit`, `PreCompact`, `SessionEnd`, `SubagentStart`,
  `SubagentStop`, and `Notification` have no 1:1 Antigravity hook event (and
  `PreInvocation`/`PostInvocation` are not mapped). Read relevant policies under
  `companies/<company>/policies/` and the repo's `.claude/policies/` directly
  when working in a company or repo.
- `PostToolUse` runs side-effects only and cannot block or inject context back
  into the conversation.
- Opaque tools (`run_workflow`, `swarm`, `define_subagent`, and
  `manage_task` with `Action: "send_input"`) fail closed on `PreToolUse`.
- Verify live hook firing with `hq doctor --json` or
  `bash core/scripts/check-hq-hooks.sh --root "$PWD" --require-ledger`. If
  hooks are not registered yet, run `hq reindex` (upgrade `hq-cli` first if
  `hq-hook` is older than the required floor).
- Never read or print secrets. Use `hq secrets exec` or `hq run`.

This file is the Antigravity equivalent of `.cursor/rules/hq.mdc`. Files under
`.agents/rules/` need `trigger:` frontmatter or Antigravity skips them.
