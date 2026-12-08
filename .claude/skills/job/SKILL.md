---
name: job
description: Deprecated alias for /schedule — recurring agent jobs on a personal or company Outpost. Prefer /schedule.
disable-model-invocation: true
allowed-tools: Read, Write, Edit, Grep, Glob, Bash, AskUserQuestion
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. Requires hq CLI."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
---

# /job → /schedule (deprecated)

`/job` is a **deprecated alias**. Load and follow `.claude/skills/schedule/SKILL.md`
for all behavior.

When invoked, tell the user once that the command is now `/schedule`, then
execute the schedule skill with the same `$ARGUMENTS`.
